# archive/shaper/ — a live BI server on the lake (archived)

> **Archived 2026-10-12.** It works (four dashboards deployed and validated, 30 offline tests
> passing at the time), but on Windows it needs Docker Desktop, WSL2, a snapshot at start and an
> API-key CLI inside the container, so it isn't the lean Power BI alternative we were after
> (DECISIONS.md 2026-10-12). Self-contained: the core never sources it. To revive it, follow the
> install steps below; every command already uses the `archive/shaper/` paths.

[Shaper](https://taleshape.com/shaper/docs/) is an open-source BI server where **every dashboard
is a SQL file**. It runs its own DuckDB, so it can read this lake's Parquet files directly. This
folder runs it in Docker next to the Quarto dashboards; it replaces nothing.

```
 R pipeline ──writes──► data/lake/*.parquet ◄──reads at start (read-only mount)── Shaper container
                                                                                 │
 sql/views.sql ──archive/shaper/shaper_init.R──► archive/shaper/init.sql ──run at start─────────┘  same views as R
 archive/shaper/dashboards/*.dashboard.sql ──shaper deploy──► dashboards at http://localhost:5454
```

**Shaper shows the lake as of its last start.** At start, `init.sql` loads every view that reads
files into a table in Shaper's own DuckDB (schema `snapshot`, `snapshot_schema` in `archive/shaper/config.yml`),
under the same view names. Reading the files across the Windows/WSL2 file bridge on every query
took 15–30 s per dashboard; from the tables it takes well under a second. After a run, restart
Shaper (the runners print the command).

| file | what it is | edit? |
|---|---|---|
| `docker-compose.yml` | the container: pinned image, port, read-only mounts, state volume | yes |
| `init.sql` | the semantic layer with container paths. **Generated**, git-ignored | no: run `archive/shaper/shaper_init.R` |
| `dashboards/*.dashboard.sql` | one file per dashboard; each `;`-separated query is one widget | yes |
| `shaper.json` | the CLI's project file: server URL and dashboards folder | rarely |
| `shaper.ps1` | the Shaper CLI on Windows, run inside the container; asks for the API key | no |

---

## Install (Windows 11, once, about 20 minutes)

Shaper ships only Linux and macOS binaries, so on Windows it runs in Docker. Docker needs a Linux
kernel. Windows Home has no Hyper-V, so the kernel comes from **WSL2**, a small virtual machine
built into Windows. You never use Linux directly; Docker Desktop hides it.

**1. Turn on WSL2.** In PowerShell **as administrator**:

```powershell
wsl --install --no-distribution
```

Reboot when asked. If it says virtualisation is disabled, enable *Intel VT-x* / *AMD SVM* in the
BIOS and run it again.

**2. Cap WSL2's memory (optional, recommended).** By default it may take half the RAM. Create
`C:\Users\<you>\.wslconfig`:

```ini
[wsl2]
memory=4GB
```

**3. Install Docker Desktop.** In a normal PowerShell:

```powershell
winget install -e --id Docker.DockerDesktop
```

Start *Docker Desktop* from the Start menu, accept the terms and keep **Use WSL 2 based engine**
(the default). Skip the sign-in, which isn't needed. Then check it:

```powershell
docker run --rm hello-world      # prints "Hello from Docker!"
```

**4. Build the lake and Shaper's views.** From the project root:

```powershell
Rscript scripts/run_rebuild.R    # skip if data/lake already exists
Rscript archive/shaper/shaper_init.R    # writes archive/shaper/init.sql
```

**5. Start Shaper.** The first start downloads the image (about 190 MB compressed, 500 MB on
disk):

```powershell
docker compose -f archive/shaper/docker-compose.yml up -d
docker compose -f archive/shaper/docker-compose.yml ps     # STATUS shows "healthy" after a few seconds
```

Open <http://localhost:5454> and create the admin user. To check the views, open **New** (an empty
dashboard) and run `SELECT count(*) FROM training_table`.

**6. Create a deploy key.** In Shaper: **Admin → API keys → new key**, tick **Deploy** only. Keep
it in your password manager. Don't paste it into a chat or a file; `shaper.ps1` asks for it
with hidden input. (`shaper login` doesn't work from Windows: it waits for a browser callback on a
random container port that isn't published.)

**7. Deploy the dashboards.**

```powershell
.\archive\shaper\shaper.ps1 ids          # only for a new dashboard file: stamps its "-- shaperid:" header
.\archive\shaper\shaper.ps1 validate     # asks for the key; runs every dashboard on the server
.\archive\shaper\shaper.ps1 deploy       # asks for the key; Overview, Customer, Features, Pipeline appear
```

To skip the prompt for a session, set `$env:SHAPER_DEPLOY_API_KEY = Read-Host -MaskInput` first.
If PowerShell refuses to run the script, run `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`
once. If the CLI inside the container ever fails, open a dashboard file, copy it into a new
dashboard in the web editor and save. That's the same thing done by hand.

---

## Daily use

| when | do |
|---|---|
| the lake was rebuilt or loaded (`run_rebuild.R`, `run_daily.R`) | `docker compose -f archive/shaper/docker-compose.yml restart` (about 20 s), then refresh the browser |
| `sql/views.sql`, `labels.horizons_days`, `tiers` or `config.yml` here changed | `Rscript archive/shaper/shaper_init.R`, then `docker compose -f archive/shaper/docker-compose.yml restart` |
| you edited a dashboard file | `Rscript archive/shaper/run_tests.R` (offline dry run), `.\archive\shaper\shaper.ps1 validate "dashboards/X.dashboard.sql"`, then `deploy` |
| you added a dashboard file | `.\archive\shaper\shaper.ps1 ids`, then the row above |
| stop / start | `docker compose -f archive/shaper/docker-compose.yml down` / `up -d`. Users and dashboards live in the `shaper-data` volume |
| upgrade Shaper | change the image tag in `docker-compose.yml`, then `up -d` |
| remove everything | `docker compose -f archive/shaper/docker-compose.yml down -v` (deletes the volume), uninstall Docker Desktop, `wsl --uninstall` |

Dashboards edited in the web UI drift away from the files: `deploy` then refuses, because it found
a conflict. Keep the files as the only source: copy a web edit back into its file by hand.
(`shaper pull` would do that, but it needs `login`, which doesn't work from Windows.)

## Writing a dashboard

A dashboard is DuckDB SQL. The cast on a column tells Shaper how to draw it, and an alias on a
filter names a variable:

```sql
SELECT 'Revenue'::SECTION;                                 -- a heading
SELECT tier::DROPDOWN_MULTI AS tiers FROM tiers;           -- a filter; sets getvariable('tiers')
SELECT snapshot_date::XAXIS, s.tier::CATEGORY, sum(revenue_7d)::LINECHART
FROM features JOIN tiers s USING (tier_rank)
WHERE s.tier IN getvariable('tiers')
GROUP BY ALL ORDER BY ALL;                                 -- one line per tier
```

Query only the views (`training_table`, `features`, `customer_day`, `labels`, `tiers`,
`calendar`, `feature_catalog`, `runs`, `events`), never `read_parquet` paths: the views are the
contract between the lake and every tool. The four dashboards here show tables, cards, struct
cards, stacked bars, lines, percentages, dropdowns, date ranges, downloads and `UNPIVOT`.
Shaper's full reference: <https://taleshape.com/shaper/docs/dashboard-sql-reference/>.

`archive/shaper/tests/test-shaper.R` dry-runs every file in `dashboards/` against a small simulated lake
(`shaper_dry_run()` in `archive/shaper/R/shaper.R`). It strips the `::TYPE` casts, gives each filter its first
option and runs every statement, so a wrong column name fails in the tests, without Docker.

## Reusing this in another project

The folder depends on the project only through **view names** and **three mounts**:

1. Copy this folder; `R/shaper.R`, `shaper_init.R`, `config.yml` and the tests come with it.
2. Point the mounts in `config.yml` *and* `docker-compose.yml` at the new project's folders (the
   test checks that they agree).
3. Make the project's view SQL go through a path function, as `views_sql(cfg, con, path)` does
   here. Every file path the SQL names is wrapped in `path()`.
4. Replace the dashboards, then run `shaper_init.R`, `up -d`, `ids` and `deploy`.

## Troubleshooting

| symptom | cause, fix |
|---|---|
| `docker` not found | Docker Desktop isn't running or isn't installed: start it from the Start menu |
| Shaper doesn't start or the views are missing: `docker compose -f archive/shaper/docker-compose.yml logs` shows an init SQL error | `init.sql` is missing, or names a folder with no files: run `run_rebuild.R`, then `shaper_init.R`, then `restart` |
| `IO Error: No files found that match the pattern "/lake/…"` | the lake moved or the mount is wrong: compare `config.yml` with `docker-compose.yml` |
| port 5454 already in use | change `"127.0.0.1:5454:5454"` to `"127.0.0.1:5455:5454"` and browse to `localhost:5455`. Leave `shaper.json` at 5454, because the CLI runs inside the container |
| dashboards show old numbers | Shaper shows the lake as of its last start: `docker compose -f archive/shaper/docker-compose.yml restart` |
| `not authenticated: please run 'shaper login'` | the API key wasn't passed: run the command through `shaper.ps1`, which asks for it |
| colleagues should see it | drop `127.0.0.1:` in `ports` and open the Windows firewall for the port. Better: a Linux server (`docs/05_adapt.qmd`) |
| slow start on a very large lake | the start loads the lake across WSL2's file bridge (about 10 s for 1,100 files); for gigabytes, a Linux server |
| container keeps restarting, logs say `chown: … Read-only file system` | a read-only file is mounted under `/data` or `/var/lib/shaper`, which the image's entrypoint chowns; mount it elsewhere, as `init.sql` is at `/init` |
