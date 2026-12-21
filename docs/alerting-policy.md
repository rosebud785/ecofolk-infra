# Alerting policy

Rules the alerts in `modules/monitoring` depend on. The alerts themselves are in `alerts.tf`.

## Scheduler invariant: nothing touches the dev database while it is stopped

Dev Cloud SQL is stopped nightly, 22:15–04:45 CT (`modules/sql_off_hours`, ecofolk-infra#14). The
DB connection failure alert (`alerts.tf`, alert 2) is a log-based metric, and a log filter cannot be
scoped to a time of day, so the alert cannot ignore that window. Anything that connects during it pages.

**The invariant:** every Cloud Scheduler job that touches the database

1. sets `time_zone = "America/Chicago"`, and
2. has no run inside the 22:15–04:45 CT stop window.

Current jobs:

| Job | Module | Schedule (CT) | Inside the window? |
|---|---|---|---|
| `sql_export` | `modules/cloudsql` | `15 5 * * *` | No (05:15) |
| `idle-sit-sweep` | `modules/idle_sit_sweep` | `0 5-21/2 * * *` in `environments/dev` | No (05:00–21:00) |
| `sync-usgs-water` | `modules/sync_usgs_water` (#98; cadence from ecofolk#1363) | `0 5 * * *` | No (05:00); enforced by this job and its tftest |
| `sync-inaturalist` | `modules/sync_inaturalist` (#174) | `30 5 * * *` | No (05:30); dev and prod |
| `sync-soils` | `modules/sync_soils` (#174) | `0 6 2 * *` | No (06:00, monthly on the 2nd); dev and prod |
| `sync-noaa-weather` | `modules/sync_noaa_weather` (#174) | `0 6 1 * *` | No (06:00, monthly on the 1st); dev and prod; each API maps `NOAA_CDO_TOKEN` (#179) |
| `sync-health` | `modules/sync_health` (#156; twice a day since #191) | `15 7,19 * * *` | No (07:15, 19:15); enforced by this job and its tftest. The 07:15 run is after the morning syncs: the app's registry puts iNat at 05:30, usgs at 05:00 and the monthly jobs at 06:00 on the 1st/2nd. The 19:15 run keeps the "ran"-line absence alert from racing the next run (#191) |
| `api-usage-sweep` | `modules/api_usage_sweep` (#244) | `0 7 * * *` | No (07:00); enforced by this job and its tftest; dev and prod |

The `idle_sit_sweep` module default (`0 */2 * * *`) does run inside the window (00:00, 02:00, 04:00).
It is safe only because `environments/dev` overrides it, so any new environment that has a stopped
database must do the same.

`sql_off_hours`' own stop and start jobs are the cause of the window, not subject to it.

`sql_export`, `idle_sit_sweep` and `sync_usgs_water` assert `time_zone == "America/Chicago"` in their
`tftest.hcl` files; `sync_usgs_water`'s also asserts no run hour falls in 22–04, and
`environments/dev/tests/scheduler_window.tftest.hcl` checks every dev job against the window. A new DB-touching job needs the same assertion and a schedule outside the window.

Origin: ef#894 (Architect ruling).
