# Juango

A Django-style web framework in Julia. Roadmap: GitHub issues on mcvmcv/Juango.

## Running tests: this machine has 30 GB of RAM and 24 cores

- **Test runs share three slots** of about 8 GB each, so the Julia runs on the machine stay under about
  24 GB together (the rest is the desktop, the database servers and other sessions; the user raised the caps
  on 2026-12-14, when the suite outgrew 6G per database while the machine still had room). Take slots with
  `~/.local/share/juango-testdb/slot.sh <n> <command>`, which waits until they're free:
  - 1 slot: a focused run (one or a few test files), one database's full suite at `JUANGO_TEST_JOBS=3`
    under a 9G cap (6G was OOM-killed once the CMS tests grew), a benchmark or a debug script (6G cap).
  - 3 slots (the whole budget): one full suite at `JUANGO_TEST_JOBS=8` under a 16G cap, about 5 minutes on
    SQLite. More jobs don't help: `django_orm.jl` alone takes about 4 minutes.
  - PostgreSQL and MySQL full suites: run them together, each at 3 jobs under a 12G cap, holding all
    3 slots between them (9G was OOM-killed on 2026-12-21 as the suite grew). Each run makes its own
    throwaway database, so they don't interfere.
  `test/runtests.jl` splits the files into `JUANGO_TEST_JOBS` groups balanced by `test/file_times.txt`
  (default 3 jobs, for smaller machines and CI); after adding long tests, refresh that file with a full
  SQLite run under `JUANGO_TEST_UPDATE_TIMES=1`. Don't go past these numbers without asking.
- **Cap every run** so it can't take the machine down (the cap covers the child processes):

      ~/.local/share/juango-testdb/slot.sh 3 env JUANGO_TEST_JOBS=8 \
          systemd-run --user --scope -q -p MemoryMax=16G -p MemorySwapMax=0 julia --project=test test/runtests.jl

- **Run only the part you're working on** while developing: `test/templates.jl`, `orm.jl`,
  `forms.jl`, `views.jl`, `admin.jl`, `services.jl`, `db.jl`, `migrations.jl` or `django_orm.jl` (Django's own ORM tests, ported), each on its
  own (they share `test/setup.jl`), under the same cap. Run the whole suite once before
  committing: about 5 minutes on SQLite.
- Juango has a precompile workload (`src/precompile.jl`). Code that takes a model, a model type
  or a queryset is marked `Base.@nospecializeinfer` with `@nospecialize` arguments, so it's
  compiled once in the workload instead of again for each of a project's models on its first
  request. Keep new ORM, admin and form code that way, and avoid closures that capture a model
  type (Julia captures its exact type). **But never on a method with a positional vararg** (`fields...`, `qargs::Q...`):
  Julia 1.12.7 and later miscompile that: called from compiled code with literal arguments, the method iterates
  only the first two (#185). Use `@nospecialize` alone there. Loading MySQL.jl invalidates part of the workload, so
  the tests load it only for MySQL; the PostgreSQL driver is Juango's own (`libpq.jl`).
- `JUANGO_TEST_DATABASE` picks the database: unset for in-memory SQLite, or a
  `postgresql://` / `mysql://` URL. A throwaway database is created on that server and
  dropped afterwards.
- `JUANGO_BROWSER_TESTS=1` adds `test/browser.jl` (live.js in headless Chromium, driven by
  `node --experimental-websocket test/browser/live.mjs`; Chromium takes a few hundred MB more).
- Don't touch the system PostgreSQL or MariaDB services. Use throwaway servers on other ports.
- Kill stray Julia processes by PID. `pkill -f <pattern>` also matches the shell running it.
