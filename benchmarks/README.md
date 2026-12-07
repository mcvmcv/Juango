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

Measured on 2026-12-07 in the evening, on an otherwise idle machine, after #406 (allocations) and #407 (start-up) (`results/results.md`, written by `bench.py`):

Machine: Intel(R) Core(TM) i5-4440 CPU @ 3.10GHz, 4 cores, Linux 6.12.117+deb13-amd64. julia version 1.13.4; Python 3.13.5, Django 5.2.19.
32 connections, 10 s per page after 3 s of warm-up; the load generator runs on the same machine (one core). Juango: `runserver` with --threads=4,1; Django: 4 gunicorn sync workers, or 4 uvicorn workers (ASGI).

### SQLite

| Page | juango | gunicorn | uvicorn |
|---|---:|---:|---:|
| JSON response | 29,802 req/s<br>p50 0.8 / p99 2.6 ms | 6,971 req/s<br>p50 4.5 / p99 6.0 ms | 1,362 req/s<br>p50 27.1 / p99 40.1 ms |
| template: 100-row loop, no database | 6,934 req/s<br>p50 4.2 / p99 10.6 ms | 712 req/s<br>p50 44.5 / p99 50.4 ms | 279 req/s<br>p50 169.5 / p99 235.5 ms |
| list: join + pagination (20 of 1000) | 6,316 req/s<br>p50 4.5 / p99 10.9 ms | 1,218 req/s<br>p50 25.8 / p99 33.7 ms | 529 req/s<br>p50 76.8 / p99 125.7 ms |
| form POST with CSRF | 21,764 req/s<br>p50 1.2 / p99 3.2 ms | 4,746 req/s<br>p50 6.5 / p99 9.7 ms | 1,186 req/s<br>p50 28.9 / p99 52.3 ms |
| admin change list (logged in) | 952 req/s<br>p50 31.1 / p99 84.4 ms | 81 req/s<br>p50 392.8 / p99 409.6 ms | 39 req/s<br>p50 843.5 / p99 996.5 ms |
| start to first response | 7.6 s | 0.3 s | 0.6 s |
| first request to each page | 48, 94, 106, 2, 220 ms | 1, 12, 44, 48, 58 ms | 3, 11, 10, 44, 71 ms |
| peak memory | 758 MB | 166 MB | 302 MB |

### PostgreSQL

| Page | juango | gunicorn | uvicorn |
|---|---:|---:|---:|
| JSON response | 29,506 req/s<br>p50 0.9 / p99 2.5 ms | 6,949 req/s<br>p50 4.5 / p99 6.0 ms | 1,216 req/s<br>p50 26.4 / p99 40.1 ms |
| template: 100-row loop, no database | 7,701 req/s<br>p50 3.8 / p99 9.6 ms | 686 req/s<br>p50 45.3 / p99 71.8 ms | 397 req/s<br>p50 77.0 / p99 232.2 ms |
| list: join + pagination (20 of 1000) | 2,892 req/s<br>p50 7.4 / p99 61.1 ms | 921 req/s<br>p50 34.2 / p99 42.6 ms | 258 req/s<br>p50 145.9 / p99 241.8 ms |
| form POST with CSRF | 20,148 req/s<br>p50 1.2 / p99 3.7 ms | 4,765 req/s<br>p50 6.6 / p99 9.1 ms | 1,177 req/s<br>p50 31.4 / p99 50.7 ms |
| admin change list (logged in) | 598 req/s<br>p50 36.8 / p99 228.6 ms | 75 req/s<br>p50 425.7 / p99 462.9 ms | 53 req/s<br>p50 191.5 / p99 1673.2 ms |
| start to first response | 7.9 s | 0.4 s | 0.6 s |
| first request to each page | 1, 92, 109, 2, 224 ms | 1, 13, 52, 60, 72 ms | 10, 12, 22, 56, 84 ms |
| peak memory | 725 MB | 185 MB | 296 MB |

What it shows:
- **Throughput:** Juango answers about 4-4.5x as many requests as Django under gunicorn on the simple pages (JSON, form POST), 10-11x on the template page, 5x on the paginated list on SQLite (3x on PostgreSQL), and 12x on the admin change list on SQLite (8x on PostgreSQL). Latency follows the same pattern: p50 is 4-13x lower.
- **Django under uvicorn is slower than under gunicorn here:** this app's views are synchronous, and Django's ASGI handler runs them one at a time per worker, in a single thread (`sync_to_async(thread_sensitive=True)`).
- **Start-up and first requests:** 7.6-7.9 s from start to the first response (3.3 s of it loading Juango), and up to 0.22 s for the first request to a page (the admin change list). Django takes 0.3-0.6 s and 10-85 ms. `manage.jl build` (a system image) is the remedy.
- **Memory:** Juango's one process peaks at 530-830 MB, against 165-305 MB for Django's four worker processes (the peak is the scope's, page cache included, and varies from run to run: the same commit measured 530 MB in the morning and 805-830 MB in the evening). Most of it is code: bare Julia is 230 MB and loading Juango takes it to about 520 MB; the data live at a time is 20-60 MB.
- **Tail latency:** on SQLite, Juango's p99 is about 3x its p50; on PostgreSQL's database pages 6-9x. Most of the difference is garbage-collection pauses, which stop every thread. Django's is 1.1-1.5x.

The previous runs (2026-11-14, a busy machine, after #101 and #102; 2026-12-07 morning, before #407) are in this file's history. Since November, #406 halved the allocations of the template, list and admin pages: on the same machine and the same day, Juango alone went from 3,822 to 7,467 req/s on the template page, 4,253 to 6,271 on the list, and 506 to 1,012 on the admin change list, with p99 halved. The earliest run (2026-11-14, idle machine, before #101 and #102) is in `results/results-95.md`.

### What this benchmark changed in Juango

#407 (start-up had grown from 7.4 to 17 s, the admin's first request from 0.19 to 0.55 s; `--trace-compile` of a start):
- **runserver's system checks** took 6.2 s to compile before the first response, and **the server's connection loop** 3 s on it: the precompile workload now runs the checks and the migrations lint, then the server itself on port 0 with a request each way over a socket. Start to first response 17.3 -> 7.6 s.
- **The admin's first change list** compiled its filter sidebar and search again for each model's queryset; they no longer specialize on it. 539 -> 220 ms.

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

