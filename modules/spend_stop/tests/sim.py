"""A small local stand-in for Google Cloud Workflows, enough to run ../workflow.yaml with a fake project.

It reads the real YAML and follows its steps and expressions, so the tests fail when the file's logic is wrong.
It is NOT Google's engine: it proves the logic, not that Google accepts the file or evaluates it the same way.
The dev run (dry_run and a pretend stop) proves that. It refuses any step or call it does not know.
"""

import base64
import datetime
import json
import pathlib
import re
import zoneinfo

import yaml

SOURCE = pathlib.Path(__file__).resolve().parent.parent / "workflow.yaml"


class Return(Exception):
    def __init__(self, value):
        self.value = value


class Jump(Exception):
    def __init__(self, target):
        self.target = target


class Raised(Exception):
    """An error inside the workflow, as `except: as: e` would see it."""


class Map(dict):
    def __getattr__(self, key):
        try:
            return self[key]
        except KeyError:
            raise Raised(f"key not found: {key}") from None


def wrap(value):
    if isinstance(value, dict):
        return Map((k, wrap(v)) for k, v in value.items())
    if isinstance(value, list):
        return [wrap(v) for v in value]
    return value


class Namespace:
    def __init__(self, **members):
        self.__dict__.update(members)


def map_get(mapping, keys):
    for key in keys if isinstance(keys, list) else [keys]:
        if not isinstance(mapping, dict):
            raise Raised("map.get needs a map")
        mapping = mapping.get(key)
        if mapping is None:
            return None
    return mapping


def get_type(value):
    names = {type(None): "null", bool: "boolean", int: "integer", float: "double", str: "string", list: "list"}
    return "map" if isinstance(value, dict) else names[type(value)]


def parse_time(value):
    parsed = datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise Raised("not RFC 3339: no time zone")
    return parsed.timestamp()


class Workflow:
    def __init__(self, env, http, now, source=None):
        self.env, self.http, self.now = env, http, now
        self.logs = []
        self.definition = yaml.safe_load(source or SOURCE.read_text())["main"]
        self.functions = {
            "default": lambda value, fallback: fallback if value is None else value,
            "get_type": get_type,
            "int": int,
            "len": len,
            "string": lambda v: str(int(v)) if isinstance(v, float) and v.is_integer() else str(v),
            "base64": Namespace(decode=lambda v: base64.b64decode(v, validate=True)),
            "json": Namespace(decode=lambda v: wrap(json.loads(v)), encode_to_string=lambda v: json.dumps(v, default=str)),
            "list": Namespace(concat=lambda items, item: items + [item]),
            "map": Namespace(get=map_get),
            "text": Namespace(
                decode=lambda v: v.decode("utf-8"),
                split=lambda v, sep: v.split(sep),
                substring=lambda v, start, end: v[start:end],
            ),
            "time": Namespace(
                parse=parse_time,
                format=lambda seconds, zone: datetime.datetime.fromtimestamp(seconds, zoneinfo.ZoneInfo(zone)).isoformat(),
            ),
            "sys": Namespace(get_env=lambda name: self.env[name], now=lambda: self.now.timestamp()),
        }

    def run(self, event):
        scope = {"input": wrap(event)}
        try:
            self.steps(self.definition["steps"], scope)
        except Return as done:
            return done.value
        raise AssertionError("the workflow ended without returning")

    def value(self, item, scope):
        if isinstance(item, str) and item.startswith("${") and item.endswith("}"):
            names = {"__builtins__": {}, "true": True, "false": False, "null": None}
            try:
                return eval(item[2:-1], {**names, **self.functions, **scope})  # the repo's own YAML
            except Raised:
                raise
            except Exception as error:
                raise Raised(f"{type(error).__name__}: {error}") from error
        if isinstance(item, dict):
            return Map((k, self.value(v, scope)) for k, v in item.items())
        if isinstance(item, list):
            return [self.value(v, scope) for v in item]
        return item

    def steps(self, steps, scope):
        names = [next(iter(step)) for step in steps]
        at = 0
        while at < len(steps):
            try:
                self.step(steps[at][names[at]], scope)
            except Jump as jump:
                if jump.target not in names:
                    raise
                at = names.index(jump.target)
                continue
            at += 1

    def nested(self, steps, scope):
        """A try or for block: it can change outer variables, but what it declares stays inside."""
        inner = dict(scope)
        try:
            self.steps(steps, inner)
        finally:
            for key in scope:
                scope[key] = inner[key]

    def step(self, body, scope):
        unknown = set(body) - {"assign", "switch", "call", "args", "result", "try", "except", "for", "steps", "return", "raise", "next"}
        assert not unknown, f"the simulator does not know {unknown}"
        if "assign" in body:
            for assignment in body["assign"]:
                for name, expression in assignment.items():
                    scope[name] = self.value(expression, scope)
        if "call" in body:
            self.call(body, scope)
        if "for" in body:
            self.loop(body["for"], scope)
        if "try" in body:
            self.attempt(body, scope)
        if "switch" in body:
            for case in body["switch"]:
                if self.value(case["condition"], scope) is True:
                    self.step({k: v for k, v in case.items() if k != "condition"}, scope)
                    break
        if "steps" in body:
            self.steps(body["steps"], scope)
        if "return" in body:
            raise Return(self.value(body["return"], scope))
        if "raise" in body:
            raise Raised(self.value(body["raise"], scope))
        if "next" in body:
            raise Jump(body["next"])

    def attempt(self, body, scope):
        try:
            self.nested(body["try"]["steps"], scope)
        except Raised as error:
            handler = body["except"]
            inner = {**scope, handler["as"]: str(error)}
            try:
                self.steps(handler["steps"], inner)
            finally:
                for key in scope:
                    scope[key] = inner[key]

    def loop(self, spec, scope):
        if "range" in spec:
            items = range(spec["range"][0], spec["range"][1] + 1)
        else:
            items = self.value(spec["in"], scope)
        for item in items:
            inner = {**scope, spec["value"]: item}
            try:
                self.steps(spec["steps"], inner)
            except Jump as jump:
                if jump.target not in ("break", "continue"):
                    raise
                if jump.target == "break":
                    break
            finally:
                for key in scope:
                    scope[key] = inner[key]

    def call(self, body, scope):
        name, args = body["call"], self.value(body.get("args", {}), scope)
        if name == "sys.log":
            self.logs.append({"severity": args["severity"], **args["json"]})
        elif name == "sys.sleep":
            pass
        elif re.fullmatch(r"http\.(get|post|patch)", name):
            assert args["auth"] == {"type": "OAuth2"}, "every call must authenticate"
            status, answer = self.http(name[5:].upper(), args["url"], args.get("query"), args.get("body"))
            if status >= 300:
                raise Raised(f"HTTP {status} from {args['url']}")
            if "result" in body:
                scope[body["result"]] = wrap({"code": status, "body": answer})
        else:
            raise AssertionError(f"the simulator does not know the call {name}")
