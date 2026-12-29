> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# Files, cache, Redis, search, feature flags, HTTP client

Official guides: `filesystem`, `cache`, `redis`, `search`, `feature-flags`, `http-client`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Absolute paths, `..` segments, or backslashes in disk paths. ✅ Relative to the disk root; rejected with `storage::InvalidPath`.
- ❌ `storage::get` on a huge file. ✅ It buffers into memory and rejects files over 8 MiB with `storage::TooLarge` — use `get_with_limit` or `read_stream`.
- ❌ Expecting a read-through disk to fall back when the primary read fails. ✅ Fallback only when the primary **lacks** the file, and it then promotes the file to the primary.
- ❌ Treating `mime_type` as a security check. ✅ It is inferred from the filename or reported by the backend, never from the bytes — validate uploads with the `validation` rules.
- ❌ Building a `memory` cache store into a fleet. ✅ Locks on it only coordinate one process and the `discard` store enforces nothing — use `database` or `redis` for locks.
- ❌ Reaching for `search:index` on every engine. ✅ `database` and `discard` keep no separate index; Meilisearch needs it before filtering, sorting, or embedders.
- ❌ `features = ["search"]` alone. ✅ Also needs a database driver feature; `#[search]` on a non-`String` field or on the model key is a compile error.
- ❌ Renaming a feature's function, or a scope's kind, while values are stored. ✅ Values live under `User|42` (`ScopeKey::new("User", 42)`); add `#[flag(name = "..")]` or keep the kind to avoid orphaning them.
- ❌ `FEATURE_STORE` naming an unregistered store. ✅ The app refuses to boot; the `database` store fails on first check without its table.
- ❌ Installing a second rustls crypto provider after boot. ✅ Building the app installs `ring` unless one exists — install another in `main` before start.
- ❌ `client::get` and assuming a 404 is an error. ✅ Non-2xx still returns `Ok(response)`; add `ensure_successful()` to turn them into errors.
- ❌ Retrying a non-idempotent request. ✅ `retry` resends the same request — only retry idempotent operations or ones with an idempotency key.
- ❌ `format!`-interpolating user input into a URL path. ✅ `url_parameters` percent-encodes each value as one path segment.

## Filesystem

```rust
use laravel::prelude::*;
use laravel::storage;

pub async fn store() -> laravel::Result<Redirect> {
    storage::put("reports/monthly.csv", "name,total\nTaylor,42\n").await?;

    Ok(Redirect::back())
}

storage::disk("s3")?.put("reports/monthly.csv", "..").await?;
```

Files live on named disks, each a local directory or an S3-compatible bucket; `FILESYSTEM_DISK`
picks the default for the top-level functions and `storage::disk(name)` selects another. Paths
are relative to the disk root — `reports/monthly.csv` on `local` is
`storage/app/private/reports/monthly.csv` — and paths starting with `/` or containing `..` are
rejected with `storage::InvalidPath`. Storage works in handlers, commands, and jobs.

| Disk | Location | Access |
|---|---|---|
| `local` | `storage/app/private` (default) | Handlers and temporary URLs |
| `public` | `storage/app/public` | Publicly at `/storage` |
| `s3` | Bucket from `AWS_*` (needs `s3` feature) | Bucket policy |

Register extra disks in `src/config/filesystems.rs` from `Filesystems::from_env(env)`
(`mod filesystems;` in `src/config/mod.rs`), naming each one:
`filesystems.add_disk("documents", LocalDisk::new("storage/app/documents"))`. Local disk roots
resolve relative to the app's base path. Custom local disks aren't served over HTTP until you
give them a mount path — `LocalDisk::new("storage/app/images").mount("/images")` allows temporary
URLs under `/images`, and chaining `.public()` also allows direct public downloads. A route
matching a mount path wins.

S3-compatible: set `AWS_ENDPOINT` and `AWS_USE_PATH_STYLE_ENDPOINT=true` for providers like
MinIO; `AWS_URL` sets the base for public URLs (e.g. a CDN). Omitting the access key and secret
falls back to the SDK's default credential chain, such as an IAM role. Laravel never alters
object ACLs, so a public URL for a private bucket exposes nothing. `AWS_PREFIX` stores files under a
prefix (`AWS_PREFIX=team` turns `reports/may.pdf` into `team/reports/may.pdf`; URLs include it,
listings don't). Extra disks: `S3Disk::new(bucket, region).credentials(..).endpoint(..).path_style()
.public_url(..)` plus `prefix(..)`, `connect_timeout(..)` (default 3.1 s), and `timeout(..)` (per
request attempt, including upload time; default none) since 0.4.0. On Laravel
Cloud, attached buckets register automatically under their disk name (replacing a built-in of the
same name) and need no `s3` feature; private buckets are reachable only through temporary URLs,
valid up to seven days, and `LaravelCloudDisk::new(bucket, endpoint, key, secret).public_url(..)`
connects from outside Cloud.

Since 0.6.0 an `S3Disk` also takes `server_side_encryption("aws:kms")`, `kms_key_id("alias/uploads")`,
`bucket_key_enabled()`, and `storage_class("STANDARD_IA")`. The disk applies them to writes, copies,
and temporary upload URLs (as `upload.headers`, so S3 rejects an upload that leaves them out), which
fixes a bucket policy that rejects unencrypted uploads with `AccessDenied`. Pass `AES256` and leave
out the KMS options for S3-managed keys; `bucket_key_enabled` turns on an S3 Bucket Key to cut KMS
calls. A struct literal for `S3Disk` needs those four fields too (or fill them from
`..S3Disk::from_env(env)`). For requests a disk has no method for,
`storage::disk("uploads")?.s3_bucket().await?` returns the disk's AWS SDK client with its `bucket`
and a `key(path)` that includes the disk's prefix — import SDK types from
`laravel::storage::aws_sdk_s3`. That client sends exactly the request you build (without the disk's
encryption and storage class), and `s3_bucket` errors on disks that aren't on S3, including fake
disks in tests.

**Read-through disks** keep an app online during a migration:
`ReadThroughDisk::new("s3", "local")` writes only to the primary and falls back to the secondary
on a miss, copying the file up so later reads hit the primary. A failed promotion still returns
the read unless you chain `.throw_on_promotion_failure()`; `.without_promotion()` disables it.
Deleting removes the file from both disks so stale copies can't resurface.

| Call | Does |
|---|---|
| `storage::put(path, contents)` | Write, replacing any existing file (atomic on local disks) |
| `storage::get(path)` / `get_with_limit(path, bytes)` | Read bytes (8 MiB default cap) |
| `storage::json::<T>(path)` | Read and deserialize |
| `storage::read_stream(path)` | Stream chunks (`file.stream.try_next()`) |
| `storage::write_stream(path, chunks)` | Stream a source into storage |
| `storage::exists(path)`, `missing`, `size`, `last_modified`, `mime_type`, `metadata` | Metadata |
| `storage::delete(path)`, `delete_many(paths)`, `copy(from, to)`, `move_to(from, to)`, `make_directory`, `delete_directory` | Mutations (`delete_many` deletes up to 1,000 files per request on S3 and Cloud and returns `storage::DeleteFailed` for the rest) |
| `disk.copy_to_disk(&other, path)`, `move_to_disk`, `copy_to_disk_as`, `move_to_disk_as` | Across disks, on disk handles |
| `storage::files(dir)`, `all_files(dir)`, `directories(dir)`, `all_directories(dir)` | Listing streams (`try_collect`) |
| `storage::download(path)?.name("..")`, `response(path)` | Download / inline (`FileResponse`) |
| `disk.url(path)`, `storage::temporary_url(path, dur)`, `temporary_upload_url(path, dur)` | URLs |
| `storage::path(path)`, `disk.path(path)?` | Local filesystem path (`Option<PathBuf>`; `None` on S3/Cloud, root for empty path) |
| `storage::fake("public")?` | Test disk with `assert_exists`, `assert_missing`, `assert_contents` |

A missing file returns `storage::NotFound` (a `500` from a handler); convert it for
user-supplied names with `Err(error) if error.is::<NotFound>() => Err(laravel::abort(404))`.
`download` and `response` return `404` themselves. `temporary_url` signs with `APP_KEY` on a local
disk and serves from the disk's mount; on S3 and Cloud it presigns straight to the bucket.
`temporary_upload_url` returns the URL, method, and headers so a browser uploads without routing
bytes through your server; `temporary_upload_url_with_type(path, dur, content_type)` (0.4.0) also
requires that `Content-Type` header (still validate the uploaded file). On a `storage::download(..)`
response, `.name(..)`, `.content_type(..)`, and `.temporary_url(dur)` (0.4.0) produce a temporary
download link; `storage::response(..)` is for inline preview. `storage::path` returns a real path
only for local disks (read-through disks return the primary's path even for fallback files; fake
disks return a path inside their temp dir), and neither file nor parent need exist — create the
directory first if a program writes there. `mime_type` is inferred from the filename or reported by the backend —
never use it for security validation. `move_to_disk*` copies first and deletes the original only
if the copy succeeds. `make_directory` creates missing parents and tolerates an existing
directory; `delete_directory` removes the whole tree. `delete_many(paths)` (0.6.0) deletes what it
can and returns a `storage::DeleteFailed` error whose `failures()` lists each remaining path with
its reason — downcast with `error.downcast_ref::<DeleteFailed>()`.

Uploads: `form.avatar.store("avatars").disk("public").await?` saves under a random filename with
an extension derived from the contents and returns the path; `store_as("avatars", format!("{id}.{ext}"))`
picks the name, and `extension()` inspects contents rather than the client's filename. Never pass
`client_name` to `store_as` — a user could overwrite another user's file. Size and type limits are
validation rules on the field, not storage options: `#[validate(required, image, max_kilobytes(2048))]`
and `#[validate(mimes("pdf"), max_kilobytes(10240))]`, documented in the `validation` guide.

On-demand disks: `storage::build(LocalDisk::new("/var/imports"))?` — not HTTP-mounted and cannot
generate URLs (downloads still work). On-demand S3 disks generate both public and temporary URLs.

Local files are mode `0644` on public disks and `0600` elsewhere; the `.laravel-storage-` prefix
is reserved for temporary files, and a write replaces the file only after every byte lands. S3 and
Cloud upload in 8 MiB parts, at most 10,000 (~78 GiB).

### Using the s3 disk only when a bucket is configured

`Filesystems::from_env` always registers an `s3` disk, but `storage::disk("s3")` errors when
`AWS_BUCKET` is empty. To keep blobs on the local disk by default and move to the bucket once it
is configured, inspect the section and fall back:

```rust
use laravel::config::filesystems::{DiskConfig, Filesystems};

fn object_disk() -> Option<laravel::storage::Disk> {
    let config = laravel::config();            // bind first: section() borrows from it
    let filesystems = config.section::<Filesystems>();
    let configured = matches!(
        filesystems.disks.get("s3"),
        Some(DiskConfig::S3(disk)) if !disk.bucket.is_empty()
    );
    configured.then(|| laravel::storage::disk("s3").ok()).flatten()
}
```

The disk needs the `s3` Cargo feature (`laravel-rust = { features = ["s3"] }`, which pulls in
`aws-sdk-s3`). Reads above 8 MiB need `get_with_limit(path, limit)`; a missing object is
`Err(e) if e.is::<laravel::storage::NotFound>()` → treat as `None`. `put(path, Vec<u8>)` streams
large values as multipart automatically, and `delete` is idempotent for missing keys (also returns
`NotFound`).

`cargo test` inherits the shell's `AWS_*` variables: with `AWS_BUCKET` set, any test that reaches
the s3 disk writes to the real bucket. Unset `AWS_*` for test runs or point them at a scratch
bucket, and delete the objects the tests created.

## Cache

```rust
use laravel::cache;

let users: u64 = cache::remember("users:count", 10.minutes(), async || {
    User::query().count().await
})
.await?;
```

| Store | Storage |
|---|---|
| `memory` | Per-process, for the process's lifetime (used when `CACHE_STORE` is unset) |
| `database` | A shared table (new apps use this) |
| `redis` | A Redis server (values on the `cache` connection, locks on `default`) |
| `failover` | `database` then `memory` |
| `discard` | Stores nothing; every read misses |

`CACHE_PREFIX` prepends every key so applications sharing a store don't collide; it defaults to a
prefix derived from the app name, like `my_app_cache_`. `cache::tables!()` in
`create_cache_table` creates `cache` and `cache_locks`; point them elsewhere with
`DB_CACHE_CONNECTION` / `DB_CACHE_TABLE` and `DB_CACHE_LOCK_CONNECTION` / `DB_CACHE_LOCK_TABLE`.
Expired rows are pruned roughly hourly, and `cache:prune [store]` prunes immediately. Cache writes
inside a transaction on the store's connection roll back with it — give the store its own
connection to keep them independent. Flushing the `redis` store deletes every key in that Redis
database regardless of prefix, so keep `cache` on its own database; on a cluster a value and a
lock with the same name collide, so name them differently.

`failover` logs a warning when a store starts failing, copies nothing between stores, and never
fails locks over — locks always target the first store so locking fails cleanly while it is down.
Define stores in `src/config/cache.rs` from `Cache::from_env(env)`:
`cache.add_store("reports", DatabaseStore::new().connection("reporting").table("report_cache"))`,
or `StoreConfig::failover(["redis", "database"])`.

| Call | Does |
|---|---|
| `cache::get::<T>(key)` | `Option<T>`; an incompatible stored value is an error, not `None` |
| `cache::put(key, &value, ttl)` | Store (JSON-serialized, any `Serialize`) |
| `cache::add(key, &value, ttl)` | Store only if absent — atomic, returns whether it stored |
| `cache::put_many([(k, v)], ttl)`, `touch(key, ttl)` | Several at once / extend without rewriting |
| `cache::remember(key, ttl, \|\| async { .. })` | Read or compute and store; errors propagate without caching |
| `cache::flexible(key, fresh, grace, \|\| async { .. })` | Stale-while-revalidate |
| `cache::pull::<T>(key)` | Read and remove |
| `cache::many([keys])` | Several values, same order |
| `cache::has(key)`, `forget(key)`, `flush()` | Presence / removal |
| `cache::increment_or_add(key, n, ttl)` | Increment, creating with `n` and `ttl`; returns the new value |
| `cache::increment(key, n)`, `decrement` | Adjust an existing counter, keeping its expiry; `None` if missing |
| `cache::memo()?`, `store("reports")?.memo()` | Per-request read memoization |
| `cache::lock(name, ttl)?` | Atomic lock shared by every process on the store |
| `cache::store("reports")?` | Named store repository with the same methods |

Concurrent misses each run the closure — coordinate with an atomic lock when the work must run
once. There is no `put_forever` / `remember_forever`: every item needs an expiration. `flexible`
returns the value directly while fresh, serves it stale while `task::background` recomputes during
the grace window, and recomputes inline afterwards, so move or clone captured data into the
closure. `remember` and `flexible` treat an undecodable cached value as a miss, so struct changes
deploy gracefully. `memo()` keeps reads in memory for the rest of the request and clears an entry
on write or forget. `cache:clear [store]` flushes by name; it cannot clear a running process's
`memory` store — restart the server. Flushing ignores `CACHE_PREFIX`, and flushing `database`
empties the whole table including other applications' rows.

Logging: raise `LOG_LEVEL=info,laravel::cache=debug` for `Cache hit`, `Cache missed`,
`Cache key written`, `Cache key forgotten`, and `Cache flushed` lines with the store name and
unprefixed key — values are never logged.

### Atomic locks

```rust
let lock = cache::lock("reports", 10.seconds())?;

if lock.acquire().await? {
    lock.release().await?;
}

let sent: Option<()> = cache::lock("invoices", 2.minutes())?
    .get(async || Ok(()))
    .await?;

let report: String = cache::lock("reports", 10.seconds())?
    .block(5.seconds())
    .get(async || Ok(String::from("...")))
    .await?;
```

Locks on `database` and `redis` span processes and servers; `memory` coordinates only inside one
process and `discard` enforces nothing. `acquire()` claims immediately and returns `bool`; `get`
acquires, runs the closure, and releases even on error, returning `None` if another process holds
it; `block(wait)` waits and fails with `LockTimeout` (a `423` from a handler) — await it directly
to match `error.is::<LockTimeout>()`. Locks taken with `acquire` or `block` must be released
explicitly: dropping or panicking does not release them, so pick a duration longer than the work
or `refresh`. Acquire the lock **before** starting a transaction it protects, so it is released
only after commit.

Across processes, pass `lock.owner().to_owned()` to the job and release there with
`cache::restore_lock("processing", &owner)?.release()`. `force_release()` releases regardless of
owner. `refresh()` resets the expiry to the original duration and returns `false` if the lock
expired or changed hands; a restored lock doesn't know its original duration, so use
`refresh_for(1.minute())`.

### Custom drivers

Implement `laravel::cache::Store` with `get`, `put`, `add`, `increment`, `forget`, and `flush` —
Laravel handles JSON, prefixes, durations, and logging. Locks are optional
(`acquire_lock`, `release_lock`, `force_release_lock`, `refresh_lock`, `lock_owner`) and rate
limiting needs `compare_and_swap(key, current, new, ttl)`. Register the factory in
`with_services` (`app.cache().extend("memcached", async |_app, _definition| Ok(..))`) and select it
with `cache.add_store("memcached", StoreConfig::custom("memcached"))` plus
`CACHE_STORE=memcached`. Per-store settings come from `StoreConfig::custom("..").settings(..)`,
read inside the factory with `definition.settings::<T>()`.

Testing: tests use the `memory` store with an isolated, empty app, so interact with the cache
directly; expirations follow the app clock, so use time travel rather than sleeping.

## Redis

```rust
use laravel::redis::{self, Commands};

redis::set_ex("user:1:name", "Taylor", 1.minute()).await?;
let name = redis::get("user:1:name").await?;
let views = redis::incr(format!("post:{id}:views"), 1).await?;
```

`redis` is an off-by-default Cargo feature; without it `laravel::redis` isn't compiled. It also
lets the cache, sessions, and queues use Redis. Two connections exist: `default`
(`REDIS_URL` or `redis://127.0.0.1:6379`, database `REDIS_DB` or 0) and `cache` (same URL,
`REDIS_CACHE_DB` or 1). A database in the URL (the `2` in `redis://redis.internal:6379/2`) applies
to both, so leave it out unless they should share. Schemes: `redis://` TCP, `rediss://` TLS,
`redis+unix:///run/redis.sock`. Percent-encode `@`, `:`, `/`, and `#` in passwords. Defaults are a
1-second connect timeout and a 5-second response timeout, overridable on `ConnectionConfig`
(`.response_timeout(10.seconds())`). Queue keys and your own keys carry **no** application prefix,
so give each environment its own databases.

Add connections in `src/config/redis.rs` from `Redis::from_env(env)`:
`redis.add_connection("reports", ConnectionConfig::new("redis://reports.internal:6379").database(2))`.
Clusters: `ConnectionConfig::cluster(["redis://10.0.0.1:6379", "redis://10.0.0.2:6379"])`
discovers the topology. A cluster supports only database 0, needs related keys in one hash slot
(group with `{user:42}:name`), and supports neither Pub/Sub nor blocking commands.

Top-level helpers return concrete types (`Option<String>` for `get`, `Vec<String>` for `lrange`,
`isize` for `incr`, `bool` for `exists`, `HashMap<String, String>` for `hgetall`); a missing key
yields `None` or an empty collection, not an error. They cover strings and keys (`get`, `set`,
`set_ex`, `set_nx`, `del`, `exists`, `expire`, `ttl`, `incr`, `decr`), hashes (`hget`, `hset`,
`hdel`, `hgetall`), lists (`lpush`, `rpush`, `lpop`, `rpop`, `lrange`, `llen`), sets (`sadd`,
`srem`, `smembers`, `sismember`), and sorted sets (`zadd`, `zrem`, `zrange`, `zscore`). For
anything else import `Commands` and use `redis::default_connection()?` or
`redis::connection("reports")?`:

```rust
let mut redis = redis::default_connection()?;

let names = redis.mget(&["user:1:name", "user:2:name"]).await?;
let token = redis.get_del("invite:42").await?;

let avatar: Option<Vec<u8>> = AsyncCommands::get(&mut redis, "avatar:42").await?;
let info: String = redis.command("CLIENT").arg("INFO").await?;
```

`AsyncCommands` (from `laravel::redis::client`) decodes a reply into another type, and
`command(name).arg(..)` builds anything without a helper — annotate the return type, or bind with
`let () =` to ignore it. Lookups are cheap handles to a shared connection, so resolve them where
needed; the connection opens on the first command, so connection errors surface there. Redis
stores strings, so serialize structured values yourself.

**Pipelines and transactions.** `pipeline(|pipe| ..)` batches commands into one round trip
(interleaving with other clients is possible); call `.ignore()` per command to drop replies.
`transaction(|tx| ..)` wraps everything in `MULTI`/`EXEC` and returns the results as a tuple —
no command can inspect an earlier result, so use Lua for conditional logic.

```rust
let (user_visits, total_visits): (i64, i64) = redis::default_connection()?
    .transaction(|tx| { tx.incr("user_visits", 1).incr("total_visits", 1); })
    .await?;
```

**Lua.** `eval(script).key(..).key(..)` exposes keys as `KEYS` and `arg(..)` as `ARGV`; the script
runs atomically and may branch on values read.

**Pub/Sub.** `publish(channel, value)` takes any `Serialize` (strings and numbers as text, structs
as JSON). `subscribe("orders")` opens a dedicated connection and returns an async stream — run it
in a console command. `Message` offers `channel()`, `pattern()`, `body()`, `text()`, and
`json::<T>()`. Pass a slice for several channels or `psubscribe("users.*")` for a glob; dropping
the stream unsubscribes. A dropped subscription reconnects for up to 30 seconds, then ends the
stream, and messages published during the gap are lost — use a queue for guaranteed delivery.

**Blocking commands** need a dedicated connection, since one multiplexed connection per name is
shared by every request (a `BLPOP` or `WATCH` would stall the rest):

```rust
let mut worker = redis::default_connection()?.dedicated().await?;

let upload: Option<[String; 2]> = worker.blpop("uploads", 5.0).await?;
```

`dedicated` opens a standalone connection to the same server and database with no response
timeout, closes it on drop, and does not reconnect — open a new one after an error.

**Lost connections.** Laravel reconnects on the next command; an in-flight read like `GET` is
retried once, while a write returns an error because the server may have executed it. After five
seconds of silence it sends a `PING` first.

**Runtime connections.** In a `booted` hook, or from handlers and commands, use
`redis::manager().add_connection(..)` / `remove_connection(..)` (or resolve `RedisManager`).
In-flight requests finish on the old connection, which closes afterwards. Registered connections
stay in memory until removed, so retire per-tenant ones.

TLS uses rustls; building the app installs its `ring` crypto provider for the whole process unless
one is already installed.

## Search

```rust
use laravel::model::model;
use laravel::search::Searchable;
use laravel::time::Timestamp;

#[model(searchable)]
pub struct Post {
    pub id: i64,
    #[search(weight = 3)]
    pub title: String,
    #[search(full_text)]
    pub body: String,
    #[search(filterable)]
    pub published: bool,
    #[search(filterable, sortable)]
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Searchable for Post {}

let posts = Post::search(terms)
    .filter(Post::published.eq(true))
    .limit(15)
    .get()
    .await?;
```

`search` is an optional Cargo feature that also needs a database driver feature. Every
`Searchable` method has a default, so an empty impl is enough. Marks:

| Mark | Purpose |
|---|---|
| `#[search]` / `#[search(text)]` | Searchable text |
| `#[search(weight = 3)]` | Rank this text field higher where the engine supports weights |
| `#[search(prefix)]` | `database` only: prefix `LIKE` (`terms%`), index-friendly |
| `#[search(full_text)]` | `database` only: word-based, relevance-ranked (needs `table.full_text([..])`) |
| `#[search(filterable)]` | Usable in filters |
| `#[search(sortable)]` | Usable in ordering |

Text marks apply to `String` fields and `filterable`/`sortable` to any scalar; a field may carry
both (`#[search(text, filterable)]`). The primary key is always indexed and filterable/orderable
without a mark but **cannot** be marked for text search — look an ID up by key in your handler
instead. A text mark on a non-`String` field or on the key is a compile error. `weight` is ignored
on `database`; dedicated engines treat `prefix` and `full_text` as plain `#[search]`. Unmarked
columns never enter the index.

| `SEARCH_ENGINE` | Needs |
|---|---|
| `database` (default) | Nothing — `LIKE` plus full-text indexes on the model's table |
| `discard` | Nothing — indexes and searches nothing, never calls your embedder |
| `meilisearch` | `MEILISEARCH_HOST` (default `http://localhost:7700`), `MEILISEARCH_KEY` (optional locally) |
| `typesense` | `TYPESENSE_HOST` (`localhost`), `TYPESENSE_PORT` (`8108`), `TYPESENSE_PROTOCOL` (`http`), `TYPESENSE_API_KEY` |
| `turbopuffer` | `TURBOPUFFER_API_KEY`, `TURBOPUFFER_REGION` (`gcp-us-central1`) |

`SEARCH_QUEUE` (default `false`) queues syncs, and `SEARCH_PREFIX` prefixes every index name and
sync lock key. The index defaults to the table name (the table itself on `database`); override with
`#[model(searchable(index = "articles"))]`. `indexed(query)` narrows which rows are searchable and
is the starting point for every search, sync, and import:

```rust
impl Searchable for Post {
    fn indexed(query: Builder<Self>) -> Builder<Self> {
        query.filter(Post::comments.exists())   // needs laravel::model::Relation
    }
}
```

Index management: `search:index [Model|index]` creates missing indexes and pushes settings —
required before filtering/sorting/embedders on Meilisearch, needed on Typesense only when adding
marked fields, and optional on Turbopuffer (which applies schema on every write); `database` and
`discard` report nothing to do. `search:delete-index [Model|index]` removes an index with its
documents and settings and succeeds even when it doesn't exist. Neither Typesense nor Turbopuffer
can retype a field, so a Rust type change needs delete-index, index, then import. Searching a
missing index returns empty results (and `null` for `raw`) rather than failing. `search:import
[Model]` upserts every `indexed` row in chunks of 500 (`--fresh` clears first) and regenerates
embeddings; `search:flush [Model]` empties an index.

Querying: `Post::search(terms)` returns a `laravel::search::Query<Post>`. `get()`, `first()`
(`Option<Post>`), `keys()` (primary keys only), `limit(n)`, `paginate(n)`, `simple_paginate(n)`
(no count; both keep the query string in page links), and `with(Post::author)` for eager loading.
Results are relevance-ranked by default; `order_by`, `latest`, and `oldest` override that.
`filter` takes `eq`, `ne`, `lt`, `le`, `gt`, `ge`, `is_in`, `is_not_in`, and every filter must
pass. `when_some(value, |query, v| ..)` and `when(bool, |query| ..)` apply conditions
conditionally. Filters must target a `filterable` field or the primary key, ordering a `sortable`
field or the primary key; compound conditions (`&`, `|`, `!`) and SQL-only conditions (`like`,
`has`, `db::raw!`) are unsupported — put those in `indexed`.

Engine-specific: Meilisearch and Typesense match whole words and prefixes with typo tolerance
(`otw` finds "Taylor Otwell", `onara` doesn't find "Carbonara"). On Typesense the primary key is
text, so it can only be filtered with `eq`, `ne`, `is_in`, `is_not_in`, and it can't filter by
`null` — those searches return an error, so index a boolean field (such as `has_author`) and filter
by it instead. Meilisearch supports `is_null`/`is_not_null`, but returns an error when a range or a
list is compared with `null`. Turbopuffer treats the last
term as a prefix and fails `order_by`/`latest`/`oldest` when terms are present. `options(json!({..}))`
merges engine settings into the request (`database` fails on `options` or `raw`); an option with
the same name as one Laravel sends replaces it, which is how you express `OR` across fields — and
it drops Laravel's own filters, so include every required condition. `raw()` returns the engine's
full JSON; Meilisearch and Typesense are asked only for primary keys unless you request more
(`attributesToRetrieve` / `include_fields`).

### Semantic and hybrid search

```rust
#[model(searchable(embedding(dimensions = 1536)))]
pub struct Post { /* ... */ }

let posts = Post::search("pasta recipes").semantic().limit(10).get().await?;

let ranked = Post::search(terms).hybrid().weights(1.0, 2.0).paginate(15).await?;
```

Meilisearch, Typesense, and Turbopuffer keep the vector in the index, so no column is needed; on
`database` the vector lives in a nullable `embedding` column (`table.vector("embedding", 1536)`,
pgvector or MariaDB 11.7+, `.index()` for HNSW on PostgreSQL) and the struct needs no field for it.
When the `ai` feature is enabled (0.5.0), Laravel generates embeddings automatically using your
configured `AI_EMBEDDINGS_PROVIDER` and the dimensions declared on your model, with document and
query hints and caching handled for you — no setup in `src/app.rs` is needed (see
`references/ai-sdk.md`). Without `ai`, or to override the embedder (another provider/model),
register an embedder function with
`app.search().embed_with(|texts: Vec<String>| async move { Ok(Vec::<Vector>::new()) })` in
`src/app.rs`
— one `laravel::db::Vector` per input, up to 100 rows per call. By default it embeds all non-empty
text-marked fields joined by blank lines; `embedding_input()` overrides the text (and syncs on
every update unless you also override `needs_reindex`), and blank text skips the embedder and
clears the stored vector.

`semantic()` ranks by cosine similarity, highest first. `database` keeps posts scoring at least
`0.4` by default; the dedicated engines cut nothing off. `min_similarity(x)` sets the cutoff (on
Meilisearch it thresholds Meilisearch's ranking score, where unrelated text scores about 0.5; on
Turbopuffer it fails). Tune it against your own data. Filters, `with`, `limit`, and pagination work
as in text search, but `order_by`/`latest`/`oldest` fail on a semantic search, as do blank terms.
`hybrid()` merges the text and semantic rankings at equal weight (`1.0`/`1.0`); `weights(text,
semantic)` adjusts, and `min_similarity` still gates the semantic half. Each engine merges
differently, so order can vary.

Let the engine embed instead: with no `embedding(..)` and no `embed_with`, set
`TYPESENSE_EMBEDDING_MODEL` (then `search:index`), `TURBOPUFFER_EMBEDDING_MODEL` (which reads an
`embedding_input` attribute; import once rather than every deploy, since billing is per token), or
`MEILISEARCH_EMBEDDING_SOURCE` (`huggingFace` / `openAi`) plus `MEILISEARCH_EMBEDDING_MODEL` (and
`MEILISEARCH_EMBEDDING_API_KEY` for OpenAI) and run `search:index` — Meilisearch embeds the first
400 bytes of marked text. Since 0.4.0 a Typesense OpenAI model also needs
`TYPESENSE_EMBEDDING_API_KEY`; after changing it, rebuild with `search:delete-index`,
`search:index`, and `search:import` (which re-embeds every document). Set `MEILISEARCH_EMBEDDER=posts` to use an embedder you configured in
the index's own settings.

### Keeping the index in sync

`create!`, `update!`, `delete`, and `destroy` sync after the write's transaction commits (a
rollback syncs nothing). Typesense and Turbopuffer reflect a write immediately; Meilisearch applies
it asynchronously. Each sync re-reads the row through `indexed` and either upserts it or removes it.
An update syncs only when a marked field or the key changed — unless the model defines `indexed` or
`embedding_input`, which sync on every update; override `needs_reindex(&self, changes: &Changes<Self>)`
with `changes.has(Post::title)` to control it. A failing engine never fails the write: the error is
reported with the model name and key, and `search::sync` or `search:import` resyncs later
(`search::sync` returns errors directly). `database` has no separate index except embeddings.

With `SEARCH_QUEUE=true` syncs run on the queue, debounced 5 seconds (up to 1 minute), retried 10
times with 1/5/30 second backoff before landing in the failed jobs table with an error like
``syncing `Post` 42: ...``. Each single-row sync also takes a lock on that row in the default cache
store so an older sync can't overwrite a newer one; a locked row releases back for a second,
counting as a try. Both need a shared cache store. Debounce windows are configurable in
`src/config/search.rs` (`debounce_for`, `max_wait`).

Bulk writes (`update()`, `insert`, `upsert`) dispatch no model events, so sync them yourself:
`search::sync(Post::query().filter(..))` accepts a query, a model, or a list, re-queries through
`indexed` in chunks of 500, upserts matches, and removes keys that vanished or no longer match.
For a bulk delete, load the models first, delete, then pass them to `search::sync` — it can't see
already-deleted rows. With `SEARCH_QUEUE=true` it dispatches one job per 500 rows, undebounced.
`search::without_syncing(async || { .. })` pauses syncing (other model listeners still run, an
explicit `search::sync` inside still syncs, and writes in a transaction never sync); follow it with
`search:import`.

### Custom engines and testing

Implement `search::Engine`: `upsert`, `delete`, `search`, `flush`, `sync_index`, and `delete_index`
(returning whether the index existed). Select it with
`EngineConfig::custom("algolia").settings(AlgoliaSettings { .. })` in `src/config/search.rs` and
register the factory with `app.search().extend("algolia", async |_app, definition| ..)`, reading
`definition.settings::<T>()`. `SEARCH_ENGINE` naming an unregistered engine fails startup.

Tests pin `SEARCH_ENGINE=database` in `src/testing.rs`, so no service is needed; a model that
declares embeddings still calls your embedder on every sync, so switch those tests to `discard`.
Engine-specific tests belong in `tests/search_engines.rs`, marked `#[ignore]`, with a dedicated
`SEARCH_PREFIX` (`test_blog_`) so deleting the test index never touches development — run them with
`cargo test -- --ignored` or `cargo test --test search_engines -- --ignored`. On MySQL and MariaDB a
full-text search can't see rows written in an uncommitted transaction, and `refresh_database` rolls
back without committing, so test `full_text` on PostgreSQL.

## Feature flags

```rust
// src/features.rs
use laravel::feature::flag;
use laravel::lottery::Lottery;

use crate::models::User;

#[flag]
pub fn new_api(user: &User) -> bool {
    user.is_staff || Lottery::odds(1, 100).draw()
}
```

`FEATURE_STORE` picks `database` (default), `memory`, or a custom store;
`DB_FEATURE_CONNECTION` and `DB_FEATURE_TABLE` (`features`) configure the database store, whose
`laravel::feature::table!()` migration needs a unique index on `name` and `scope` so concurrent
first checks converge. `memory` keeps values per process, is used when no database is configured,
and suits tests and local development.

A flag function receives its scope and returns `bool`, or `Option<T>` for a rich value (`T` must be
`Serialize + Deserialize + Clone`; `Some` is active with that variant, `None` is inactive). It may
be `async` returning `laravel::Result<bool>` — an error propagates without storing, and the next
check retries — and may take `Inject<T>` / `Section<T>` after the scope, resolved only on the first
check. The function runs once per scope and the result is stored, so a lottery draw happens once
and sticks; a stored value that no longer deserializes re-runs the function. `#[flag]` generates a
unit struct with the function's name — pass it when checking, and reference it through the module
(`features::new_api`) because a bare `let new_api` binds the struct. `#[flag(name = "new_api")]`
preserves the stored name across a rename; without it, renaming orphans existing rows.

Scopes: user models implement `HasFeatures` automatically, so `user.features().active(flag)` and
`.value(flag)` work after extracting `Authenticated<User>`; a `Team` implements it manually with
`fn feature_key(&self) -> ScopeKey { ScopeKey::new("Team", self.id) }`, and the kind must stay
short and permanent. Each flag is typed to its scope, so checking a team flag on a `User` fails to
compile. A flag taking `&User` is inactive for guests without running; take `Option<&User>` to
evaluate guests too (all guests share one stored value), or call `feature::guest::<User>()`.
Application-wide flags take no scope and use the top-level `feature::active(..)`. Values resolve
once per request and are cached in memory for the rest of it.

| Call | Checks |
|---|---|
| `user.features().active(flag)` / `.value(flag)` | Per user |
| `team.features().active(flag)` | Per team (custom `HasFeatures`) |
| `feature::active(flag)` | Application-wide |
| `feature::guest::<User>()` | The guest scope directly |
| `user.features().all()` | Every flag for that scope type as a JSON object |
| `feature::load(flag, &teams)` | Eager-loads values before a loop (avoids N+1) |
| `RequireFeature::new(flag)` | Route middleware — `400` when inactive, `.otherwise(handler)` to customize |
| `ShareFeatures::<User>::new()` | Web middleware exposing `feature(name)` to templates |
| `feature::find("name")` / `feature::defined()` | Lookup as `AnyFlag` / iterate every defined flag |

Updating a flag's value with `feature::update`/`set` (JSON body) expects the flag's type — `true`
for a `bool` flag, `"seafoam-green"` for `ButtonColor::SeafoamGreen`; a mismatched value returns
`422` naming the flag without changing the store.

`user.features().all()` returns stored names with inactive flags as `false` and rich values as
JSON, which you share from an Inertia `share` method or via `ShareFeatures`. Passing an undefined
name to the template `feature(..)` fails rendering. Hiding UI does not protect a route — check the
flag in the handler or attach `RequireFeature` (one per flag; team-scoped flags need custom
middleware).

Updating: `activate(flag)` for booleans, `activate_with(flag, value)` for rich values,
`deactivate(flag)`, and `forget(flag)` to delete the row so the next check re-runs the function.
`feature::everyone()` applies `activate` / `activate_with` / `deactivate` to every stored entry —
but only entries that exist, so users never checked still get the function's result; update the
function too, or `forget` to make every scope re-evaluate. `feature:purge name..` deletes rows
(no names = all), with `--except` and `--except-defined` (purge only flags no longer in code).

Flags by name: `feature::find(&input.name)` returns `Option<AnyFlag>`, and every check and mutation
accepts it with rich values as JSON — an invalid JSON value returns `422` naming the flag without
writing.

Custom stores implement `laravel::feature::FeatureStore`: `get_many`, `add` (atomic, returning any
existing value), `set`, `update_all`, `forget`, `purge`, and `stored_names`; optionally
`defined_for` for flags a remote service knows about. Register with
`app.features().extend("redis", |_app| async { Ok(RedisFeatureStore) })` and set
`FEATURE_STORE=redis`.

Testing: tests use an isolated `memory` store starting empty, so no table is needed.
`feature::fake(flag, true)` pins a value across all scopes;
`feature::fake(flag, Some(ButtonColor::TartOrange))` pins a rich one;
`feature::fake_using(flag, |user| user.id == 1)` varies by scope. Prefer `feature::fake` over
`Lottery::fix` in HTTP tests, because session garbage collection and `ShareFeatures` may consume
fixed draws first.

## HTTP client

```rust
use laravel::http::client;

let response = client::get("https://example.com/users").await?;
```

Start with `get`, `post`, `put`, `patch`, `delete`, or `head`, chain options, and await. Awaiting
sends the request and buffers the body. **Non-2xx statuses still return `Ok(response)`** — `?`
only fails when the request couldn't be sent or timed out; add `ensure_successful()` (on the
request or the response) to convert them to `Error::Status`.

| Method | Returns |
|---|---|
| `status()` | `StatusCode`, compares with integers (`== 404`) |
| `successful()`, `redirect()`, `failed()`, `client_error()`, `server_error()` | `bool` |
| `header("x-name")`, `headers()` | `Option<&str>` / `&HeaderMap` |
| `url()` | Final URL after redirects |
| `bytes()`, `text()` | Body (`&Bytes` / `&str`), synchronous since already buffered |
| `json::<T>()` | Deserialized body |

Request data: `json(..)` for any `Serialize`; `query(..)` with pairs, a `json!` object, or a
`Serialize` struct (omitting `None` fields) — chain several calls or use `json!` when types differ;
`form(..)` for URL-encoded bodies; `body(text, content_type)` for raw; `body_file(path, content_type)`
to stream from disk. Headers: `header(k, v)`, `headers([..])`, `accept(..)`, `accept_json()`.
Auth: `token(..)` (Bearer), `basic_auth(user, pass)`, or a custom header like `x-api-key`.
`redact_url()` keeps only scheme and host in traces, logs, and errors — use it for webhook URLs
with a secret in the path. `Authorization`, `Proxy-Authorization`, and `Cookie` are redacted
automatically.

Attachments: `attach("report", Attachment::from_path(".."))` streams from disk (relative paths
resolve against the base path), `Attachment::from_data(bytes, "avatar.png")` sends memory, and
`.named(..)` / `.mime(..)` override. A `form` alongside them is sent as multipart fields. Forward
an incoming `UploadedFile` with `.attach("photo", &form.photo)` **inside the handler** — Laravel
cleans up temporary uploads when the request ends, so not in a job or background task.

Reusable requests: `client::base_url("https://api.github.com").token(..).accept_json().ensure_successful()`
returns a `PendingRequest` you can call `get("/user")`, `post(..)` and so on against. URL
parameters: `client::get("https://api.github.com/repos/{owner}/{repo}").url_parameters([("owner", "laravel"), ("repo", "framework")])`
percent-encodes each as one path segment; `{+name}` expands without encoding (for a full base URL).

Timeouts default to 30 seconds for the whole response and 10 seconds to connect; `timeout(3.seconds())`
overrides per request and a timeout surfaces as `Error::Connection` with `error.is_timeout()`.

Retries: `retry(3, 100.milliseconds())` or `retry(5, Backoff::exponential(100.milliseconds()))`
(100/200/400/800 ms); the final attempt's error is returned. A `429` or `503` with `Retry-After`
(seconds or an HTTP date) waits at least that long if it fits the remaining budget, otherwise the
client stops immediately. `total_timeout(5.seconds())` caps all attempts plus backoff, so a
3-second `Retry-After` fits in 5 seconds while a 24-hour one fails at once. `retry_when(|error, attempt| ..)`
(1-indexed) narrows what is retried.

`client::Error` has four variants: `Connection` (no response — unreachable, TLS failure, timeout),
`Status` (non-2xx via `ensure_successful` or `retry`; `error.response()` inspects it), `Decode`
(`json()` mismatch), and `Invalid` (unbuildable request). Converting one with `?` into a handler's
return reports it and responds `500`, logging the URL and the start of the body.

Concurrency: pass requests straight to `task::try_join!` (since 0.4.0 requests no longer need
`.send()`), or map over inputs and `.buffered(5)` to bound concurrency while preserving order.

Streaming: `stream()` resolves to a `StreamedResponse` as soon as headers arrive. Consume its body
once with `chunks()` (raw bytes, pipeable into `storage::write_stream`), `events()` (server-sent
events, each with `data()` and `json()`), or `into_response()` to buffer the rest. It exposes the
same `status()`/`header()` helpers, and the timeout applies per chunk read, so long-lived streams
don't time out. Faked streamed responses arrive line by line.

Configuring the client: every top-level helper dispatches through one shared `Client`, reusing
pooled TCP/TLS connections, defaults (`timeout` 30 s, `connect_timeout` 10 s, `user_agent`
`Laravel-Rust/<version>`), and hooks. Register a customized one with `app.instance(Client::new().timeout(10.seconds()).connect_timeout(5.seconds()).user_agent("Acme/1.0").before_sending(|request| request.header("x-tenant", "acme")).after_response(|response| { .. }))`
inside `with_services` — `app.instance` rather than a lazy singleton, so it exists if another
service sends a request during boot. `before_sending` hooks run in registration order before each
dispatch and can inspect `request.url()` to scope themselves; `after_response` sees every response,
including retry attempts and fakes. `configure_transport(|transport| ..)` exposes reqwest's
`ClientBuilder` (import `reqwest` from `laravel::http::client::reqwest` so versions match) for
custom CAs, mutual TLS, proxies, or redirect policy — on the shared client or, per request, on an
isolated pool. A dedicated `Client` belongs in a service registered once in `src/app.rs`, not
constructed per request, since each has its own pool.

Logging: `LOG_LEVEL=info,laravel::http::client=debug` logs method, URL, status, and `duration_ms`
(or the failure) with credentials and query strings stripped. With distributed tracing each attempt
gets its own span and `traceparent` header.

Testing: `client::fake()` intercepts requests (default: an empty `200`) and must stay alive while
you exercise the app; each test's fake is isolated. `.with(pattern, response)` matches anywhere in
the URL with `*` wildcards, in registration order, taking a status code, string, JSON value, or
`client::response()` builder (`.status(402).json(..)`); `client::failed_connection()` yields
`Error::Connection`. Faked requests still run hooks and retry logic, without sleeping between
attempts. `client::sequence().push(..).push(..)` varies responses (useful for retry tests) and
`.when_empty(..)` sets the fallback once exhausted; a closure over `&Request` can branch on the
outgoing request. Inspect with `assert_sent(|request| ..)`, `assert_not_sent(..)`,
`assert_sent_count(n)`, `assert_nothing_sent()`, `sent()`, and `recorded()` (pairs of request and
response). `Request` exposes `method()`, `url()`, `header(name)`, `has_header(name, value)`,
`headers()`, `body()`, `data()`, `json::<T>()`, `files()`, and `has_file(name, file_name)`.
`prevent_stray_requests()` fails unmatched requests with `Error::Invalid`;
`allow_stray_requests(["http://127.0.0.1:5000/*"])` permits specific live hosts while blocking the
rest. Third-party SDKs with their own internal client bypass the fake.

Guides: <https://laravel.com/rust/docs/filesystem> ·
<https://laravel.com/rust/docs/cache> ·
<https://laravel.com/rust/docs/redis> ·
<https://laravel.com/rust/docs/search> ·
<https://laravel.com/rust/docs/feature-flags> ·
<https://laravel.com/rust/docs/http-client>
