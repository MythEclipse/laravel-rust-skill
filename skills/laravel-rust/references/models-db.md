> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Database, queries, and models

Official guides: `database`, `queries`, `pagination`, `schema`, `migrations`, `seeding`,
`models`, `model-relationships`, `factories`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ `features = ["database"]` alone — compile error. ✅ Add a driver: `database-sqlite`, `database-postgres`, or `database-mysql`.
- ❌ `f64` for money — binary floats round. ✅ `laravel::numeric::Decimal`; databases store it exactly and it serializes as a string.
- ❌ Deriving `Clone`/`Debug`/`Serialize` on a `#[model]` struct. ✅ `#[model]` derives all three — adding them is a conflicting-impl error.
- ❌ Naming a field `query`, `find`, `create`, `update`, `delete`. ✅ Those clash with generated methods; rename and map with `#[column("query")]`.
- ❌ Expecting `select`/`add_select` on a model query. ✅ Model queries always select every column; use `db::table` for a column subset, `with_count` for related aggregates.
- ❌ Relying on `insert`/`db::table` to set timestamps. ✅ Only model writes maintain `created_at`/`updated_at`.
- ❌ Letting a form write arbitrary columns. ✅ Use a fill struct (`#[laravel::input(fills = Post)]` + `..input`).
- ❌ Building SQL by string concatenation with user values. ✅ Typed columns, `col(..)`, or `db::raw!` for the rare raw fragment.

## Declaring models

```rust
use laravel::model::model;
use laravel::numeric::Decimal;
use laravel::str::Uuid;
use laravel::time::{Timestamp, civil::Date};

#[model]
pub struct Invoice {
    pub id: Uuid,
    pub number: String,
    pub subtotal: Decimal,
    #[default]
    pub paid: bool,
    pub due_on: Option<Date>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}
```

| Convention | Rule | Override |
|---|---|---|
| Connection | Default connection | `#[model(connection = "directory")]` |
| Table | Struct name in snake case, pluralized (`BlogPost` → `blog_posts`) | `#[model(table = "people")]` |
| Key | The `id` field | `#[key]` on another field |
| Column | The field's name | `#[column("is_admin")]` on the field |
| Route key | The key | `#[model(route_key = "slug")]` |

Key generation follows the key type: integers are assigned by the database, `Uuid` gets a
time-ordered v7 on create, `Ulid` gets a ULID, and `String` must be supplied.

Supported field types: integers, floats, `Decimal`, `bool`, `String`, `Vec<u8>`, `Timestamp`,
`civil::{Date,Time,DateTime}`, `Uuid`/`Ulid`, `IpAddr`/`Ipv4Addr`/`Ipv6Addr`, `Json<T>` /
`serde_json::Value` / `#[derive(db::Json)]`, `#[derive(Enum)]`, `Vector`,
`Encrypted<T>`, `PasswordHash`, `RememberToken`. Any may be wrapped in `Option<T>`.

Enum and JSON columns:

```rust
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Plan { Free, Pro }

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, db::Json)]
pub struct Preferences { pub theme: String, pub notifications: bool }
```

Enum columns work with typed queries and writes: `Customer::plan.eq(Plan::Pro)`.
Update one JSON key in place with `values!`:

```rust
use laravel::db::values;

user.update_values(values! { "preferences->theme": "dark" }).await?;
```

Query JSON keys with `path`: `User::preferences.path("theme").eq("dark")`.

## Retrieving

```rust
let posts = Post::all().await?;

let posts = Post::query()
    .filter(Post::published_at.is_not_null())
    .order_by(Post::published_at.desc())
    .limit(10)
    .get()
    .await?;

let post: Option<Post> = Post::find(1).await?;
let post = Post::find_or_fail(id).await?;          // 404 with ModelNotFound
let posts = Post::find_many([1, 2, 3]).await?;
let post = Post::first_where(Post::title.eq("Hello")).await?;
let post = Post::query().filter(..).first().await?;
let post = Post::query().filter(..).first_or_fail().await?;
let titles = Post::query().pluck(Post::title).await?;   // Vec<T>
let title  = Post::query().filter(..).value(Post::title).await?; // Option<T>
let ids = users.keys();
```

`find_or_fail` renders ``No query results for model `Post` with the key `1`.`` for JSON
clients and a 404 page for browsers.

### Typed columns

`#[model]` generates a typed column constant per field. Comparisons are type-checked, so
comparing a column with the wrong type fails to compile.

| Method | Columns | SQL |
|---|---|---|
| `eq`, `ne`, `lt`, `le`, `gt`, `ge` | All | `=`, `<>`, `<`, `<=`, `>`, `>=` |
| `is_in(values)`, `is_not_in(values)` | All | `in`, `not in` (empty `is_in` matches nothing) |
| `between(low, high)` | All | `between .. and ..` |
| `is_null()`, `is_not_null()` | `Option<T>` | `is null`, `is not null` |
| `like(pattern)`, `like_case_sensitive(pattern)` | Text | `like`, `%`/`_` wildcards |
| `starts_with`, `ends_with`, `contains` | Text | `like`, with the text escaped |
| `is_past()`, `is_future()` | `Timestamp` | compare with now |
| `is_today()`, `is_before_today()`, `is_after_today()` | `Timestamp` | compare date with today (UTC) |
| `asc()`, `desc()` | All | ordering |

Combine with `&`, `|`, `!`:

```rust
Post::query()
    .filter(Post::title.starts_with("Laravel") & Post::votes.ge(10))
    .filter(Post::updated_at.gt(Post::created_at))
    .order_by(Post::votes.desc())
    .get()
    .await?;
```

Escape to SQL only when needed: `db::raw!("extract(dow from created_at) = 1")`.

### Query builder (`db::table`)

```rust
use laravel::db::{self, col};
use serde::Serialize;

#[derive(db::FromRow, Serialize)]
struct User { id: i64, name: String, email: String }

let users: Vec<User> = db::table("users")
    .filter(col("active").eq(true) & col("votes").gt(100))
    .order_by(col("created_at").desc())
    .limit(10)
    .get()
    .await?;
```

| Method | Returns |
|---|---|
| `get::<T>()` | `Vec<T>` |
| `first::<T>()` | `Option<T>` |
| `find::<T>(id)` | `Option<T>` |
| `sole::<T>()` | The only row — 404 if none, 500 if several |
| `value::<T>(column)` | One column of the first row |
| `pluck::<T>(column)` | One column of every row |
| `exists()` | `bool` |
| `count()` | `u64` |
| `min/max/sum::<T>(column)` | `Option<T>` |
| `avg(column)` | `Option<f64>` |

A query is an ordinary value — cloneable, storable, and reusable; nothing executes until
awaited. `get::<(String, String)>()` decodes tuples for partial selects.

Other builder surface: `select([..])`, `where`-style `filter`, `or_where`, `where_in`,
`where_between`, `where_null`, subqueries and `exists`, `join`/`left_join`, `union`,
`group_by`, `having`, `order_by`, `limit`/`offset`, `chunk`, `cursor`, `insert`, `upsert`,
`update`, `delete`, `increment`, `decrement`, `lock_for_update`, and `db::raw!`.

Transactions:

```rust
db::transaction(async |tx| {
    db::table("accounts").filter(col("id").eq(1)).decrement("balance", 25).await?;
    db::table("accounts").filter(col("id").eq(2)).increment("balance", 25).await?;

    Ok(())
})
.await?;
```

## Creating, updating, deleting

```rust
use laravel::model::{create, update};

let post = create!(Post { title: "My first post", user: &user }).await?;
update!(post { published_at: laravel::now() }).await?;
post.delete().await?;
```

`create!` returns the stored model with its generated key, timestamps, and DB defaults. It
accepts `&str` for `String`, `T` for `Option<T>`, `laravel::now()` for `Timestamp`, and a
plain-text password for `PasswordHash` (hashed automatically).

Fill structs are the safe path from request input:

```rust
#[laravel::input(fills = Post)]
#[validate(authenticated)]
pub struct NewPost {
    #[validate(required, max_length(255))]
    pub title: String,
    #[validate(required)]
    pub body: String,
}

let post = create!(Post { user: &user, ..input }).await?;
```

`#[fill(column = "nickname")]` maps a differently named column; `#[fill(skip)]` keeps a field
out of the write (use `..&input` to still read it afterwards). Explicit fields before `..input`
override the struct.

Partial updates with `Sometimes<T>`:

```rust
#[laravel::input]
#[validate(authenticated)]
pub struct EditProfile {
    #[validate(required, max_length(255))]
    pub name: Sometimes<String>,
    #[validate(max_length(1000))]
    pub bio: Sometimes<Option<String>>,
}
```

`update!(user { ..&input })` skips every `Missing` field, so those columns keep their values.

Other write methods: `first_or_create`, `update_or_create`, `upsert`, `replicate`,
`increment`, `decrement`, `fresh`, `refresh`, `is`, `is_not`, `load`, `without_relations`.

## Hooks

```rust
use laravel::model::{Changes, Draft, Hooks, model};

#[model(hooks)]
pub struct Article { pub id: i64, pub title: String, pub slug: String, pub locked: bool }

impl Hooks for Article {
    async fn creating(article: &mut Draft<Self>) -> laravel::Result<()> {
        if let Some(slug) = article.get(Article::title).map(|title| title.slug()) {
            article.set(Article::slug, slug);
        }
        Ok(())
    }

    async fn updating(&mut self, changes: &Changes<Self>) -> laravel::Result<()> {
        if changes.has(Article::title) {
            laravel::abort_if(self.locked, 409)?;
            self.slug = self.title.slug();
        }
        Ok(())
    }

    async fn deleting(&self) -> laravel::Result<()> {
        laravel::abort_if(self.locked, 409)
    }
}
```

`creating` receives a `Draft` (no instance exists yet) with `get(column)`/`set(column, value)`.
Hooks run **before** the write and may mutate values or abort.

## Events

```rust
use laravel::event::{Event, listener};
use laravel::model::Created;

#[listener]
async fn send_welcome_email(event: Event<Created<User>>) -> laravel::Result<()> {
    let user = &event.model;
    Ok(())
}
```

`Created<M>`, `Updated<M>`, `Deleted<M>` fire after each single-model write. `Updated` carries
`event.changes` (`has`, `old`, `new`, iteration). Inside a transaction, listeners wait for
commit and are skipped on rollback unless marked `#[listener(at_dispatch)]`. Queued listeners
(`#[listener(queued)]`) carry only the key and reload the record — so they can't subscribe to
`Deleted`.

Mute events: `.quietly()` on a create/update, `delete_quietly()`, or wrap a block in
`model::without_events(async { .. })` (hooks still run).

Hooks and events run only for writes on model instances. Bulk `insert`, `db::table` writes,
and `update_values` bypass both.

## Migrations

```rust
// database/migrations/0001_01_01_000000_create_posts_table.rs
use laravel::db::Transaction;

pub async fn migrate(tx: &mut Transaction<'_>) -> laravel::Result<()> {
    tx.schema().create("posts", |table| {
        table.id();
        table.foreign_id("user_id").constrained();
        table.string("title");
        table.text("body").nullable();
        table.timestamps();
    });

    Ok(())
}
```

`table.id()`, `string`, `text`, `integer`, `big_integer`, `foreign_id`, `boolean`, `json`,
`jsonb`, `timestamp`, `timestamps`, `soft_deletes`, `decimal`, `uuid`, `ulid`, and `vector`
cover most columns; `.nullable()`, `.unique()`, `.index()`, `.default(..)`, `.constrained()`
are the common modifiers. `timestamp_tz`/`timestamps_tz`/`soft_deletes_tz` exist only on the
`0.x` branch — **not** in 0.3.0.

Framework tables ship as macros: `laravel::cache::tables!()`, `laravel::feature::table!()`,
`laravel::queue::tables!()`, `laravel::session::table!()`, `laravel::workflow::tables!()`.

## Pagination

```rust
let posts = Post::query().filter(..).paginate(15).await?;         // Paginator
let posts = Post::query().filter(..).simple_paginate(15).await?;  // SimplePaginator
let posts = Post::query().filter(..).cursor_paginate(15).await?;  // CursorPaginator
```

`Paginator` serializes items under `data` beside `current_page`, `last_page`, `per_page`,
`total`, `from`, `to`, `path`, `first_page_url`, `last_page_url`, `prev_page_url`,
`next_page_url`, and `links`. Methods: `items`, `into_items`, `map`, `has_more_pages`,
`url(page)`, `page_name`, `previous_page_url`, `next_page_url`, `with_query_string`,
`appends(query)`, `with_path(path)`, `on_each_side(count)` (default 3).

## Connections

- `db::table("users")` uses the default connection; `#[model(connection = "..")]` selects a
  named one.
- `default_connection()`, `connection()`, `connection_for()`, `default_connection_for::<Sqlite>()`.
- Define extra connections in `src/config/database.rs` with `Database::from_env(env)` +
  `add_connection("reporting", ConnectionConfig::new(url))`.
- Read/write replicas and sticky reads are supported; `fresh`/`refresh` bypass sticky state.

Guides: <https://laravel.com/rust/docs/database> ·
<https://laravel.com/rust/docs/queries> ·
<https://laravel.com/rust/docs/models> ·
<https://laravel.com/rust/docs/model-relationships> ·
<https://laravel.com/rust/docs/schema> ·
<https://laravel.com/rust/docs/migrations> ·
<https://laravel.com/rust/docs/pagination>
