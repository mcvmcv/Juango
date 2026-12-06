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

