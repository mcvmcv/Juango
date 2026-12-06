# Juango against Django

The same small app in both frameworks: the same models, views, data, middleware and (shared)
templates. Pages:

| Page | What it does |
|---|---|
| `/json/` | a small JSON response |
| `/template/` | a template with a 100-row loop (`{% cycle %}`, `{% if %}`, filters), no database |
| `/posts/?page=3` | 20 of 1000 posts with their authors (one join), paginated, through a template |
| `/form/` (POST) | a three-field form with a CSRF token, validated |
| `/admin/.../post/` | the admin change list for posts, logged in: 100 rows, a search box and a filter |

- `juango/`: the Juango app (`project.jl`).
- `django/`: the Django app (`benchproj/`, `benchapp/`).
- `templates/`: the templates, shared by both.
- `loadgen.c`: a small HTTP/1.1 load generator, in the manner of wrk. It's single-threaded with epoll and keeps connections alive, reopening one when the server closes it.
- `bench.py`: runs everything and writes `results/results.md` and `results/results.json`.

## Running it

    cd benchmarks
    python3 -m venv .venv && .venv/bin/pip install "django==5.2.*" gunicorn "uvicorn[standard]" "psycopg[binary]"
    (cd juango && julia --project -e 'import Pkg; Pkg.instantiate()')
    .venv/bin/python bench.py                                   # SQLite
    BENCH_PG=postgresql://user@host:5432/postgres .venv/bin/python bench.py --db sqlite postgres

PostgreSQL runs need a server where the user can create databases (`bench_juango` and
`bench_django` are dropped and created again). Each server runs on its own, in a systemd scope
capped at 5 GB, which is also where its peak memory is read from.

Measured per server:
- Requests per second and latency percentiles for each page: 32 connections for 10 s, after 3 s of warm-up.
- The time from starting the server to its first response.
- The time of the first request to each page, which in Julia includes compiling the code the page needs. These come after a login and a GET of the form page, so the form's and the admin's code is partly compiled already.
- Peak memory, including all of gunicorn's or uvicorn's worker processes.

Both apps run with `DEBUG` off, no access log, persistent database connections, Juango's default middleware (plus `MessageMiddleware`, which Django's admin needs) and the same number of workers or threads as cores.

## Results

Measured on 2026-12-07 in the morning, on an otherwise idle machine, after the allocation work of #406 (`results/results.md`, written by `bench.py`):

Machine: Intel(R) Core(TM) i5-4440 CPU @ 3.10GHz, 4 cores, Linux 6.12.117+deb13-amd64. julia version 1.13.4; Python 3.13.5, Django 5.2.19.
32 connections, 10 s per page after 3 s of warm-up; the load generator runs on the same machine (one core). Juango: `runserver` with --threads=4,1; Django: 4 gunicorn sync workers, or 4 uvicorn workers (ASGI).

### SQLite

| Page | juango | gunicorn | uvicorn |
|---|---:|---:|---:|
| JSON response | 25,608 req/s<br>p50 0.9 / p99 3.9 ms | 7,195 req/s<br>p50 4.3 / p99 6.5 ms | 1,334 req/s<br>p50 25.0 / p99 50.9 ms |
| template: 100-row loop, no database | 7,561 req/s<br>p50 3.8 / p99 11.5 ms | 685 req/s<br>p50 45.2 / p99 70.1 ms | 408 req/s<br>p50 89.6 / p99 175.7 ms |
| list: join + pagination (20 of 1000) | 6,385 req/s<br>p50 4.5 / p99 13.1 ms | 1,194 req/s<br>p50 26.2 / p99 35.8 ms | 522 req/s<br>p50 74.3 / p99 138.0 ms |
| form POST with CSRF | 17,652 req/s<br>p50 1.3 / p99 4.9 ms | 4,872 req/s<br>p50 6.4 / p99 9.4 ms | 1,179 req/s<br>p50 30.6 / p99 50.7 ms |
| admin change list (logged in) | 990 req/s<br>p50 28.9 / p99 83.6 ms | 80 req/s<br>p50 395.7 / p99 445.9 ms | 39 req/s<br>p50 832.1 / p99 992.1 ms |
| start to first response | 17.3 s | 0.3 s | 0.5 s |
| first request to each page | 1, 94, 133, 2, 539 ms | 1, 13, 45, 55, 55 ms | 3, 17, 11, 42, 74 ms |
| peak memory | 530 MB | 165 MB | 289 MB |

### PostgreSQL

| Page | juango | gunicorn | uvicorn |
|---|---:|---:|---:|
| JSON response | 26,622 req/s<br>p50 0.9 / p99 3.4 ms | 7,192 req/s<br>p50 4.3 / p99 6.6 ms | 1,183 req/s<br>p50 25.0 / p99 44.1 ms |
| template: 100-row loop, no database | 7,587 req/s<br>p50 3.8 / p99 12.1 ms | 693 req/s<br>p50 44.9 / p99 61.6 ms | 413 req/s<br>p50 87.7 / p99 164.6 ms |
| list: join + pagination (20 of 1000) | 2,826 req/s<br>p50 7.5 / p99 64.8 ms | 904 req/s<br>p50 34.2 / p99 52.2 ms | 269 req/s<br>p50 143.5 / p99 232.8 ms |
| form POST with CSRF | 16,669 req/s<br>p50 1.3 / p99 5.3 ms | 4,930 req/s<br>p50 6.3 / p99 9.3 ms | 1,028 req/s<br>p50 28.8 / p99 52.6 ms |
| admin change list (logged in) | 584 req/s<br>p50 39.2 / p99 234.5 ms | 75 req/s<br>p50 423.4 / p99 459.6 ms | 53 req/s<br>p50 592.8 / p99 1403.5 ms |
| start to first response | 17.1 s | 0.4 s | 0.6 s |
| first request to each page | 1, 93, 133, 5, 543 ms | 1, 16, 45, 60, 70 ms | 3, 24, 19, 60, 70 ms |
| peak memory | 537 MB | 186 MB | 304 MB |

What it shows:
- **Throughput:** Juango answers about 3.5x as many requests as Django under gunicorn on the simple pages (JSON, form POST), about 11x on the template page, 5x on the paginated list on SQLite (3x on PostgreSQL), and 12x on the admin change list on SQLite (8x on PostgreSQL). Latency follows the same pattern: p50 is 4-14x lower.
- **Django under uvicorn is slower than under gunicorn here:** this app's views are synchronous, and Django's ASGI handler runs them one at a time per worker, in a single thread (`sync_to_async(thread_sensitive=True)`).
- **Start-up and first requests:** 17 s from start to the first response, and up to 0.55 s for the first request to a page (the admin change list). Django takes 0.3-0.6 s and 10-75 ms. This is worse than in November (7.4 s and 0.2 s): Juango has grown since (GIS, the Django REST framework port, the ecosystem apps), and loading it takes longer. `manage.jl build` (a system image) is the remedy.
- **Memory:** Juango's one process peaks at 530-540 MB, against 165-305 MB for Django's four worker processes. Most of it is code: bare Julia is 230 MB and loading Juango adds the rest; the data live at a time is 20-60 MB.
- **Tail latency:** on SQLite, Juango's p99 is about 3x its p50; on PostgreSQL's database pages 6-9x. Most of the difference is garbage-collection pauses, which stop every thread. Django's is 1.1-1.5x.

The previous run (2026-11-14, a busy machine, after #101 and #102) is in this file's history. Since then, #406 halved the allocations of the template, list and admin pages: on the same machine and the same day, Juango alone went from 3,822 to 7,467 req/s on the template page, 4,253 to 6,271 on the list, and 506 to 1,012 on the admin change list, with p99 halved. The earliest run (2026-11-14, idle machine, before #101 and #102) is in `results/results-95.md`.

### What this benchmark changed in Juango

#406 (fewer allocations per request; allocation profiles of each page, then the biggest sites first):
- **Templates and i18n:** a for loop's scope is reused within a render, loop and cycle state is held by reference instead of copied and boxed, translation catalogues and format settings are read without a lock, and the date, number and join filters write into a buffer kept per task. The template page went from 5,351 to 571 allocations per request.
- **ORM and admin:** datetimes are parsed without a regex; a model instance keeps its database in a field instead of a Dict entry (whose first entry allocated the Dict's tables for every object loaded); SQLite reuses prepared statements per connection; the admin change list reverses each row's link once per page and keeps rows as small mutable structs. The paginated list went from 2,551 to 1,152 allocations, the admin change list from about 17,900 to 9,019.

#101 and #102 (after the first run):
- **First requests:** ORM, admin and form code compiled again for each project model on its first request (4.75 s for the list page). It's now compiled once in Juango's precompile workload, for every model.
- **PostgreSQL start-up:** LibPQ.jl's dependencies invalidated about 4,000 of Juango's compiled methods when they loaded. Juango now talks to libpq directly (`src/db/backends/libpq.jl`).
- **Templates compile in the background** and are interpreted until the compiled function is ready.
- **Per query:** no global lock and no settings Dict built to find the database; the pool waits on a condition rather than polling.

The first run:

Profiling the slowest cases found:
- **PostgreSQL queries took 2.4 ms each:** LibPQ's `async_execute` waits for every result through a FileWatching watcher, which adds about 2 ms of wake-up latency (and builds debug log messages on every loop). Juango now sends the query without blocking and waits with `poll(2)` for the first millisecond, then yields to other tasks. A query now takes about 0.1 ms. The PostgreSQL list page went from 337 to 2,436 req/s, and the admin from 92 to 576.
- **Result values were parsed one at a time through a dynamic type:** LibPQ's `result[i, j]` works out the value's type for every cell. They're now read column by column.
- **`{{ obj.attr }}` on a model rebuilt the model's property names on every lookup:** `hasproperty` called `propertynames`. The names are now cached per model.
- **Templates are now compiled to Julia functions (#94):** the template page renders about 2.3x as fast as when interpreted.

