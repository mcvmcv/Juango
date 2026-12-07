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

