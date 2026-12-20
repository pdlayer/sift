# ADR 0001: движок rqbit через UniFFI

## Решение

Берём `librqbit` 9.1.0 как библиотеку, оборачиваем в Rust-крейт `sift-engine` и отдаём в Swift через UniFFI 0.33 (proc-macro, генерация из dylib).

## Почему не libtorrent

- libtorrent — C++, для Swift нужен C-шим и ручной маршалинг.
- rqbit — Rust, UniFFI даёт типизированный Swift API без ручного FFI.
- rqbit закрывает uTP, шифрование, DHT, PEX, LSD, лимиты, выбор файлов, fastresume, v1 и гибриды.

## Что теряем

- **BEP-52 (v2)** — rqbit не умеет чистые v2-торренты. Гибриды качаются по v1. Нужно детектить v2-only и объяснять в UI, не зависать.
- **I2P** — нет, ниша.
- **Super-seeding** — нет, ниша.

## Последствия

- BEP-52 идёт в roadmap, возможна upstream-контрибуция в rqbit.
- Если появится блокирующая дыра — запасной вариант libtorrent + C-шим, движок изолирован за UniFFI-контрактом `Engine`.
