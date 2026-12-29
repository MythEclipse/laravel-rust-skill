> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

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
- ❌ Reading `post.comments` without loading it. ✅ Relationships are never lazy-loaded; `.with(Post::comments)` or `post.comments()` — an unloaded field panics.
- ❌ `HasOne<Profile>` / `BelongsTo<User>` when the row may be missing. ✅ `HasOne<Option<Profile>>` / `BelongsTo<Option<User>>` — loading a non-optional one errors.
- ❌ Passing untrusted input as a column name to `select`/`order_by`. ✅ Quote names and allowlist user-supplied columns; quoting prevents injection, not data exposure.
- ❌ Naming a `#[model]` field or method `load_where`. ✅ Since 0.4.0 `#[model]` generates a `load_where` relationship loader; rename the field and map the column with `#[column("load_where")]`.
- ❌ `table.timestamp_tz`/`timestamps_tz`/`soft_deletes_tz` in 0.3. ✅ They arrived in 0.4.0 (`timestamp with time zone` on PostgreSQL, same as `timestamp` elsewhere).
- ❌ A scoped nested binding between unrelated models. ✅ Since 0.4.0 a nested `{child:key}` or `scope_bindings` route whose bound models have no relationship answers `500` naming both models — add the relationship or call `.without_scoped_bindings()`.
- ❌ `required_if(ids, [1, 2])` to compare a whole array. ✅ Arrays in conditional rules match any value since 0.4.0; use `required_if(ids, json!([1, 2]))`.
- ❌ Editing or renaming a migration that has already run. ✅ Migrations are forward-only; write a new migration (`drop_column`, `alter`).
- ❌ Chaining a custom factory state after `count(n)`. ✅ Call state methods first — `count` returns `Many<T>`, which has no custom methods.
- ❌ Running `migrate:fresh` against a shared database. ✅ It drops every table and view, including ones created outside Laravel.
- ❌ A `String` field reading a PostgreSQL `ip_address` column. ✅ Since 0.6.0 `table.ip_address(..)` creates `inet`, not `varchar(45)` — use `std::net::IpAddr`, or keep the column as `table.string("ip_address").length(45)`.
- ❌ Relying on the old default table for an irregular model name (`Feedback` → `feedbacks`). ✅ Since 0.6.0 it is `feedback`; keep the old table with `#[model(table = "feedbacks")]` and `.references("feedbacks")` in migrations instead of `.constrained()`.
- ❌ Naming `RelationCount` in a signature. ✅ Since 0.6.0 relationship counts return `laravel::model::RelationAggregate<u64>`; calls like `.ge(3)` are unchanged.
- ❌ Expecting MySQL/MariaDB `upsert` to match conflicts on an unlisted unique index. ✅ Since 0.6.0 it fails with a unique violation; the identifying columns need their own unique index on every database.

## Models

### Declaring models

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

`#[default]` marks a column with a database default, so `create!` may omit it and receives the
database-assigned value back.

| Convention | Rule | Override |
|---|---|---|
| Connection | Default connection | `#[model(connection = "directory")]` |
| Table | Struct name in snake case, pluralized (`BlogPost` → `blog_posts`) | `#[model(table = "people")]` |
| Key | The `id` field | `#[key]` on another field |
| Column | The field's name | `#[column("is_admin")]` on the field |
| Route key | The key | `#[model(route_key = "slug")]` |

Since 0.6.0 Laravel uses new English plural/singular rules, so a few default table names changed:
`Feedback` → `feedback`, `Medium` → `media`, `Schema` → `schemas`, `CameraLens` →
`camera_lenses`, `Travel` → `travel`, `Energy` → `energies`. Your code still compiles, so check
any model whose name is uncountable or irregular; keep the old table with
`#[model(table = "feedbacks")]` (and in migrations use
`table.foreign_id("feedback_id").references("feedbacks")` instead of `.constrained()`, which
follows the same rules). The `plural` and `singular` string helpers return the new spellings too.

Key generation follows the key type: integers are assigned by the database, `Uuid` gets a
time-ordered v7 on create, `Ulid` gets a ULID, and `String` must be supplied. Since 0.4.0
`laravel::str::Ulid` is its own lowercase type: generate with `laravel::str::ulid()` (not
`Ulid::new()`), it displays/serializes/stores lowercase and parses either case, and only
`laravel::str::Ulid` implements `ModelKey`. Existing uppercase ULID keys on PostgreSQL/SQLite no
longer match — lowercase them in a migration (`UPDATE posts SET id = lower(id)`, plus referencing
columns, dropping/re-adding FK constraints around the update).

Supported field types: integers, floats, `Decimal`, `bool`, `String`, `Vec<u8>`, `Timestamp`,
`civil::{Date,Time,DateTime}`, `Uuid`/`Ulid`, `IpAddr`/`Ipv4Addr`/`Ipv6Addr`, `Json<T>` /
`serde_json::Value` / `#[derive(db::Json)]`, `#[derive(Enum)]`, `Vector`,
`Encrypted<T>`, `PasswordHash`, `RememberToken`. Any may be wrapped in `Option<T>`. Since 0.4.0
`create!`, `update!`, and fill structs accept a plain `T` or `&T` for a `Json<T>` column (a form's
`Vec<String>` fills a `Json<Vec<String>>` column).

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

Query JSON keys with `path`: `User::preferences.path("theme").eq("dark")`. Separate nested keys
with `->` and index arrays with `[n]`: `path("notifications->email")`, `path("languages[0]")`.

### Values over several columns

When one value spans several columns, derive `db::Embed` and mark the model field `#[embed]`:

```rust
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, db::Embed)]
pub struct Money { pub amount: i64, pub currency: String }

#[model]
pub struct Order {
    pub id: i64,
    #[embed]
    pub total: Money,
    #[embed(prefix = "refunded")]
    pub refunded: Money,
}
```

`total` maps to `total_amount`/`total_currency`; `#[embed(prefix = "")]` uses the inner field
names unprefixed. Each sub-field is a typed column (`Order::total.amount.gt(1000)`), `eq`/`ne`
compare the whole value, updates write only the changed sub-columns, and JSON serializes the
field as a nested object.

### Retrieving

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
clients and a 404 page for browsers. `pluck`/`value` infer the column's exact Rust type.

#### Typed columns

`#[model]` generates a typed column constant per field. Comparisons are type-checked, so
comparing a column with the wrong type fails to compile. Each accepts an owned value, a
reference, or another column of the same type; `String` columns also accept `&str`, and
`Option<T>` columns accept `T`.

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
Typed columns also work anywhere the builder expects a column: `order_by`, `pluck`,
`group_by([Post::user_id])`.

#### Aggregates

`count` → `u64`, `avg` → `Option<f64>`, and `sum`/`min`/`max` → `Option<T>` of the column's type:

```rust
let published = Post::query().filter(Post::published_at.is_not_null()).count().await?;
let has_drafts = Post::query().filter(Post::published_at.is_null()).exists().await?;
let total_votes: Option<i64> = Post::query().sum(Post::votes).await?;
let average_votes: Option<f64> = Post::query().avg(Post::votes).await?;
```

#### Comparing with subqueries

Call `select_column` to narrow a model query to one column or aggregate, then pass it to `is_in`
or any comparison:

```rust
let commented = Comment::query()
    .join("posts", Post::id.eq(Comment::post_id))
    .filter(Post::featured.eq(true))
    .select_column(Comment::user_id);

let posts = Post::query().filter(Post::user_id.is_in(commented)).get().await?;

let average = Post::query().select_column(Post::votes.avg());
let popular = Post::query().filter(Post::votes.gt(average)).get().await?;
```

Any typed column, column aggregate (`count`, `count_distinct`, `sum`, `avg`, `min`, `max`), or
single-column `db::table` query works.

#### Scopes

Define a scope as an associated function returning `db::Condition`, then pass it to `filter`:

```rust
use laravel::db::Condition;

impl Post {
    pub fn popular() -> Condition { Post::votes.gt(100) }
    pub fn is_published() -> Condition { Post::published_at.is_not_null() }
    pub fn by(user: &User) -> Condition { Post::user_id.eq(user.id) }
}

let posts = Post::query().filter(Post::popular() & Post::is_published()).get().await?;
```

Give scopes names distinct from column fields (`is_published`, not `published_at`). A scope that
also needs ordering, limits, or eager loads takes and returns `Builder<Self>` and is chained with
`scope`:

```rust
use laravel::db::Builder;

impl Post {
    pub fn trending(query: Builder<Post>) -> Builder<Post> {
        query.filter(Post::votes.gt(10)).order_by(Post::votes.desc()).limit(10)
    }
}

let posts = Post::query().filter(Post::is_published()).scope(Post::trending).get().await?;
```

#### Chunking and streaming

`chunk_by_id` paginates by primary key, so the loop may update or delete the rows it reads:

```rust
use laravel::stream::TryStreamExt;

let mut pages = Post::query().filter(Post::votes.eq(0)).chunk_by_id(100);

while let Some(posts) = pages.try_next().await? {
    for post in posts {
        post.delete().await?;
    }
}
```

`lazy_by_id` yields one model at a time from the same paged queries, `chunk_by_id_desc` and
`lazy_by_id_desc` walk keys from highest to lowest, and `chunk` paginates using the query's own
`order_by`. Since 0.4.0 `chunk_by_id`/`lazy_by_id` support UUID, ULID, and string keys as well
as integers; a page ending with a `NULL` key returns an error instead of silently skipping rows.
All chunked methods eager-load relationships requested with `with` per page;
`cursor` streams individual rows over a single query and therefore cannot eager-load.

#### Ordering

```rust
let posts = Post::query()
    .order_by(Post::votes.desc())
    .order_by(Post::title)
    .get()
    .await?;

let posts = Post::query().latest(Post::created_at).limit(10).get().await?;
```

`latest` orders newest first, `oldest` oldest first. `in_order_of` sorts by the position of a
value in a list, with unlisted values last, and is type-checked against the column:

```rust
let tickets = Ticket::query()
    .in_order_of(Ticket::priority, [Priority::Urgent, Priority::High])
    .order_by(Ticket::created_at)
    .get()
    .await?;
```

`[Priority::Urgent]` compiles; `["urgent"]` does not.

#### Comparing models

`is` and `is_not` compare primary keys and database connections only, so a model with updated
columns still matches its original record while a same-key row from another connection does not.
Loaded `#[belongs_to]`/`#[has_one]` relationships support both directly
(`comment.user.is(&post.user)`). For value-level comparison derive `PartialEq` and use `==`; for
an unloaded `#[belongs_to]`, compare the foreign key (`post.user_id == user.id`).

### Route model binding

Declare the model as a handler parameter and Laravel resolves it from the route parameter
matching the struct name in snake case (`{post}` for `Post`, `{blog_post}` for `BlogPost`). A
missing record or unparseable value returns `404` automatically.

```rust
route.get("/posts/{post}", posts::show);
route.get("/blog/{post:slug}", blog::show);   // bind by another column

pub async fn show(post: Post) -> Page { inertia::render("Posts/Show", props! { post }) }
```

A custom key after the colon must be text, an integer, a UUID, or a ULID; naming a field that
doesn't exist fails with a `500` naming it. Pass a model instead of a raw key to `route!` and
`redirect!`: `redirect!(posts::show, &post)`. When a route binds two parameters of one model type,
extract one and resolve the other with `request.model::<User>("friend").await?`.

Nested routes: with a custom key (`/users/{user}/blog/{post:slug}`) the child is scoped to the
parent automatically. With a primary key it binds independently unless you call `scope_bindings`
on the route, the nested `resource!`, or the group. Laravel resolves the scoped child through a
relationship matching the pluralized child parameter name (`User::posts`), supporting
`#[has_one]`, `#[has_many]`, `#[belongs_to_many]`, and through relationships, then falls back to
the child's `#[belongs_to]` or the sole relationship. Has-one-of-many and filtered relationships
never scope bindings. Since 0.4.0, when the handler binds both models and **no** relationship
connects them, Laravel answers `500` naming both models instead of binding the child unscoped
(and a hand-written `RouteModel` always fails as a scoped child); a preceding plain (non-model)
parameter still binds unscoped. Opt a route out with `without_scoped_bindings`.

Since 0.6.0 `resource!` route parameters follow the new English singular rules: `caches` now uses
`{cache}` (was `{cach}`), `media` uses `{medium}` (was `{media}`), `data` uses `{data}` (was
`{datum}`), and `lenses` uses `{lens}` (was `{lense}`). The handler parameter still matches the
model's struct name, so re-check any resource whose module name is uncountable or irregular.

### Creating, updating, deleting

```rust
use laravel::model::{create, update};

let post = create!(Post { title: "My first post", user: &user }).await?;
update!(post { published_at: laravel::now() }).await?;
post.delete().await?;
```

`create!` returns the stored model with its generated key, timestamps, and DB defaults. It
accepts `&str` for `String`, `T` for `Option<T>`, `laravel::now()` for `Timestamp`, and a
plain-text password for `PasswordHash` (hashed automatically). Omitting a required column fails
at compile time with a message listing the missing fields; when a fill struct, `creating` hook,
or relationship builder supplies it, the check moves to runtime.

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

Outside a request, derive `Fill` with `#[fills(Post)]` (plus `Validate` if you want to check it)
and call `input.validate().await?` yourself.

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

Creating related models in one call:

```rust
let post = create!(Post {
    title: "Hello",
    user: User { name: "Abigail", email: "abigail@laravel.com", password: "secret" },
})
.await?;

let posts = create!([Post { title: "One", user: &user }, Post { title: "Two", user: &user }]).await?;
```

`#[belongs_to]` parents insert before the main row; `#[has_one]`, `#[has_many]`,
`#[belongs_to_many]`, and polymorphic counterparts insert after. Both forms wrap every insert in
one transaction and hydrate the new relationships in memory.

Building a create in steps — `Post::create()` exposes a setter per column and relationship plus
`.fill(input)`; `post.update()` does the same for updates with `fill`, `increment`, `decrement`:

```rust
let mut create = Post::create().user(&user).fill(input);

if user.email_verified_at.is_some() {
    create = create.published_at(laravel::now());
}

let post = create.await?;
```

Other write methods: `first_or_create`, `update_or_create`, `upsert`, `replicate`,
`increment`, `decrement`, `fresh`, `refresh`, `is`, `is_not`, `load`, `without_relations`.

#### Finding or creating

```rust
let user = User::first_or_create(
    User::email.eq(email),
    create!(User { name, password, .. }),
)
.await?;
```

`eq` values combined with `&` in the lookup are copied into the insert automatically (the
trailing `..` tells `create!` the condition supplies them); non-equality clauses only filter.
`update_or_create` takes the same arguments but updates an existing match. Since 0.4.0 both
require a lookup condition at compile time, and both pin the initial lookup to the write
connection.

Chain `.found_or_created()` to learn which happened:

```rust
use laravel::model::FoundOrCreated;

let user = User::first_or_create(User::email.eq(email), create!(User { name, password, .. }))
    .found_or_created()
    .await?;

if let FoundOrCreated::Created(user) = &user {
    mail::to(user).queue(Welcome::new(user)?).await?;
}

let user = user.into_model();
```

A concurrent losing insert resolves to `Found`, so the welcome email goes out once. Add a unique
index on the lookup columns so the losing insert's constraint violation is caught and the
winning row fetched.

#### Inserting many rows and upserting

`insert` writes all rows in one statement and returns the count; `row!` checks required columns
at compile time:

```rust
use laravel::model::row;

let inserted = User::insert(row!([
    User { email: "taylor@laravel.com", name: "Taylor", password: "secret" },
    User { email: "abigail@laravel.com", name: "Abigail", password: "secret" },
]))
.await?;

let affected = User::upsert(rows, [User::email], [User::name]).await?;
```

Map a dynamic list with single-row `row!(User { .. })`. `insert` still sets timestamps and hashes
`PasswordHash` columns. `upsert` takes rows, the identifying unique columns, and the columns to
update. Same-typed columns go in an array, mixed types in a tuple:

```rust
Post::upsert(posts, [Post::id], [Post::votes, Post::views]).await?;
User::upsert(users, [User::email], (User::name, User::email_verified_at)).await?;
```

The identifying columns must have a unique index, as with the query builder's `upsert`. Neither
`insert` nor `upsert` runs hooks, dispatches events, or creates nested related models. Since 0.6.0
a row that conflicts with an existing row on another unique index fails with a unique violation
(MySQL and MariaDB previously updated that other row).

#### Replicating

`..shipping.replicate()` copies the columns, gives a fresh key and timestamps, and skips loaded
relationships. Exclude columns with `.except(..)`, using an array or a tuple for mixed types:

```rust
let billing = create!(Address { kind: "billing", ..shipping.replicate() }).await?;

let copy = create!(Flight {
    ..flight.replicate().except((Flight::last_flown_at, Flight::last_pilot_id))
})
.await?;
```

A create builder also accepts the copy via `.fill(shipping.replicate())`.

#### Updating and deleting many rows

Pass a query to `update!` for one bulk `UPDATE` without loading rows; it returns the affected
count, maintains `updated_at`, and accepts `views += 1`, `..input`, and `user: &editor`:

```rust
update!(user.posts().filter(Post::published_at.is_null()) {
    published_at: laravel::now(),
})
.await?;

update!(Post::query().filter(!Post::published_at.is_null()) { views += 1 }).await?;
```

`update!(post.tags() { featured: true })` works on `#[belongs_to_many]` too, and
`Post::query().filter(..).update().published_at(laravel::now()).await?` builds one dynamically.
For writes setters can't express, call `update_values` with `db::values!` — filters, table,
connection, and `updated_at` still apply, but column names and types are not compile-checked.
Bulk updates never instantiate models, so hooks and events do not run.

`+=`/`-=` inside `update!` emit an atomic `views = views + 1` for integer, float, and `Decimal`
columns; `post.increment(Post::views, 1)` and `post.decrement(Post::votes, 1)` do the same.
Since 0.5.0 `update!` and `UpdateBuilder` keep an explicit `updated_at` value even when it equals
the value the model already holds, instead of replacing it with the current time.

`destroy([1, 2, 3])` loads each model before deleting so hooks and events still run and returns
the count. `delete` on a query deletes matching rows directly and skips both. Model query deletes
and bulk updates support `order_by` and `limit`, so
`Post::query().oldest(Post::created_at).limit(1000).delete().await?` prunes in bounded batches.
`post.tags().delete()` on a `#[belongs_to_many]` deletes the related rows themselves — use
`detach` to unlink.

#### Reloading

`fresh` fetches a new `Option<Post>` (or `None` if deleted); `refresh` reloads the model in place
along with its loaded relationships. `post.update_values(..)` reloads like `refresh`. Since 0.4.0
both read from the write connection so a lagging replica can't return stale data after a write.

### Serializing models

`#[model]` derives `Serialize`, so models go straight into `Json(post)`, `props! { post }`, and
`data! { post }`. Every column is included by default. `#[serde(skip)]` (or
`#[serde(skip_serializing)]`) hides a column. `PasswordHash`, `RememberToken`, and `Encrypted<T>`
do not implement `Serialize` and are rejected at compile time unless skipped.

Unloaded relationships are omitted automatically (aggregates appear only when requested), as is
framework metadata such as the connection a record came from. Standard Serde attributes work:
`#[serde(rename = "..")]` on a column, `#[serde(rename_all = "camelCase")]` on the struct (which
also renames relationships and aggregates), and `#[serde(skip_serializing_if = "Option::is_none")]`.
Derive `Deserialize` only when you need to read a model back from JSON.

For a different JSON shape, define a response struct deriving `Serialize` and return it.

### Hooks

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
Hooks run **before** the write and may mutate values or abort. Every method has a default no-op.

### Events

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
`Deleted`, and their `changes` tracks names without values (`has(column)`, `columns()`).

Mute events: `.quietly()` on a create/update, `delete_quietly()`, or wrap a block in
`model::without_events(async { .. })` (hooks still run).

Hooks and events run only for writes on model instances. Bulk `insert`, `upsert`,
`db::table` writes, query `update`/`delete`, and `update_values` bypass both.

### Testing models

Seed with factories, exercise the routes, and assert with the database assertions, with
`refresh_database` enabled so each test starts from a migrated schema:

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn users_can_delete_their_posts(app: Application) -> laravel::Result<()> {
    let user = User::factory().create().await?;
    let post = Post::factory().for_(Post::user, &user).create().await?;

    app.delete(&format!("/posts/{}", post.id)).acting_as(&user).await.assert_redirect();

    app.assert_model_missing(&post).await;

    Ok(())
}
```

Auto-increment sequences keep counting across tests, so assert against the keys your models
returned rather than hard-coded IDs like `1`.

## Relationships

### Declaring relationships

A relationship field carries an attribute and its wrapper type; it is not a column, and it stays
unloaded until you request it.

```rust
use laravel::model::{BelongsTo, BelongsToMany, HasMany, HasOne, model};

#[model]
pub struct Post {
    pub id: i64,
    pub user_id: i64,
    pub title: String,

    #[belongs_to]
    pub user: BelongsTo<User>,
    #[has_many]
    pub comments: HasMany<Comment>,
    #[belongs_to_many]
    pub tags: BelongsToMany<Tag>,
}
```

| Attribute | Type | Default foreign key |
|---|---|---|
| `#[has_one]` | `HasOne<Option<Profile>>` | `{parent_struct}_id` on the child |
| `#[has_many]` | `HasMany<Post>` | `{parent_struct}_id` on the child |
| `#[belongs_to]` | `BelongsTo<User>` / `BelongsTo<Option<User>>` | `{field}_id` on this model |
| `#[belongs_to_many]` | `BelongsToMany<Tag>` | join table of both names alphabetically, `{model}_id` each side |
| `#[morph_to]` | `MorphTo<Commentable>` | `{field}_type` + `{field}_id` |
| `#[morph_one]` / `#[morph_many]` | `MorphOne<Option<Image>>` / `MorphMany<Comment>` | points at the child's `#[morph_to]` |
| `#[has_one_through]` / `#[has_many_through]` | `HasOneThrough<..>` / `HasManyThrough<..>` | two existing relationships |
| `#[morph_to_many]` / `#[morphed_by_many]` | `MorphToMany<Tag>` / `MorphedByMany<Post>` | points at the join row's `MorphKey` |

Override keys per attribute: `#[has_many(foreign_key = "author_email", local_key = "email")]`,
`#[belongs_to(foreign_key = "author_email", owner_key = "email")]`, and
`#[belongs_to_many(table = "role_user", foreign_join_key = "member_id", related_join_key = "role_id")]`.
Wrap the target in `Option` whenever a row may be missing — loading a non-optional `HasOne<Profile>`
or `BelongsTo<User>` errors when there is no parent.

`#[has_one(latest_of_many)]` selects the largest primary key (`oldest_of_many` the smallest);
pass a column to order by it (`latest_of_many = Order::placed_at`) or use
`of_many(Order::price, max)`. Ties break on the larger key for `max`/`latest_of_many` and the
smaller for `min`/`oldest_of_many`; rows with a `NULL` ordering column are excluded.

Through relationships reference two existing relationships
(`#[has_many_through(Project::environments, Environment::deployments)]`), inherit their keys, and
are read-only — create through the intermediate model instead. `#[has_one_through]` adds the
`latest_of_many` option directly on the attribute.

A `filter` narrows a relationship to a subset (`#[has_many(filter = !Post::published_at.is_null())]`);
it works with `has`, `has_where`, `doesnt_have_where`, `with`, and `with_count`, uses typed
columns and scopes, and is supported by every attribute except `#[morph_to]`. On
`#[belongs_to_many]` it may constrain join-row columns
(`#[belongs_to_many(filter = Membership::level.eq("admin"))]`), and write methods then only touch
matching join rows. Creating through a filtered relationship auto-populates its `eq` columns.

### Querying related models

Calling a relationship as a method returns a builder scoped to that parent:

```rust
let drafts = user.posts().filter(Post::published_at.is_null()).order_by(Post::created_at.desc()).get().await?;
let count = user.posts().count().await?;
user.posts().filter(Post::votes.lt(-10)).delete().await?;
```

Each `filter` call is parenthesised, so an `|` inside it can never escape the parent scope. On
`#[belongs_to_many]` the method returns `model::ManyToMany`, which exposes join writes plus
`get()`/`count()`; call `.query()` first to chain `filter` or `order_by`.

### Filtering by related rows

```rust
let authors   = User::query().has(User::posts).get().await?;
let popular   = User::query().has_where(User::posts, Post::votes.gt(10)).get().await?;
let lurkers   = User::query().doesnt_have(User::posts).get().await?;
let quiet     = User::query().doesnt_have_where(User::posts, Post::votes.gt(10)).get().await?;
```

`User::posts.exists()` and `User::posts.exists_where(condition)` produce composable
`db::Condition`s for `|`, `&`, `!`, and nesting inside `has_where`. Relationship counts compare
with `eq`, `ne`, `lt`, `le`, `gt`, `ge`, and `between` on whole numbers:

```rust
let prolific = User::query().filter(User::posts.count().ge(3)).get().await?;
let popular  = User::query().filter(User::posts.count_where(Post::votes.gt(10)).ge(3)).get().await?;
let busiest  = User::query().order_by(User::posts.count().desc()).limit(10).get().await?;
```

Since 0.6.0 `count()` and `count_where` return `laravel::model::RelationAggregate<u64>` (was
`laravel::model::RelationCount`); calls such as `User::posts.count().ge(3)` are unchanged, but
replace the type name if a signature names it. You may also filter and sort by a relationship's
sum, average, minimum, or maximum with the same comparisons:

```rust
let top_authors = User::query()
    .with_sum(User::posts, Post::votes)
    .order_by(User::posts.sum(Post::votes).desc())
    .paginate(25)
    .await?;

let admired = User::query()
    .filter(User::posts.avg(Post::votes).ge(10.0))
    .get()
    .await?;
```

For models with no related rows, `sum` evaluates to `0` while `avg`, `min`, and `max` evaluate to
`NULL`, so add `.has(...)` when you want to exclude them.

### Eager loading

```rust
let posts = Post::query().with(Post::user).get().await?;              // one query
let posts = Post::query().with((Post::user, Post::comments)).get().await?;  // one per relationship
let users = User::query().with(User::posts.with((Post::comments, Post::tags))).get().await?;
```

Since 0.4.0 you can filter an eager load and choose whether models without a match stay in the
results:

| Method | Which parents appear | Which related rows load |
|---|---|---|
| `with_where(User::posts, published)` | All users | Matching posts only |
| `with_required(User::posts)` | Only users with at least one post | All their posts |
| `with_required_where(User::posts, published)` | Only users with at least one matching post | Matching posts only |

`with_count_where(User::posts, published)` counts matching rows without loading them, and
`load_where(User::posts, published)` loads only matching rows for a model or list you already
hold. A filtered relationship (`has(User::published_posts)`) still works for `has`/`doesnt_have`;
for eager loading prefer `with_where`/`with_required`.

Constraining an eager load passes a closure to the relationship's `query`. `limit`/`offset` apply
per parent, so always include an `order_by`:

```rust
let users = User::query()
    .with(User::posts.query(|posts| {
        posts.filter(!Post::published_at.is_null())
            .order_by(Post::published_at.desc())
            .limit(3)
    }))
    .get()
    .await?;
```

`with` and `query` chain in either order and nest at any depth.

Aggregates without loading rows — read them from the matching method on the relationship field:

```rust
let users = User::query()
    .with_count(Post::comments)          // user.posts.count()
    .with_sum(User::posts, Post::votes)  // user.posts.sum(Post::votes) -> i64/f64/Decimal
    .with_avg(User::posts, Post::votes)  // -> Option<f64>
    .with_max(User::posts, Post::published_at)  // -> Option<T>
    .with_min(User::posts, Post::published_at)
    .with_exists((User::posts, User::profile))  // user.posts.exists()
    .get()
    .await?;
```

`sum` returns `0` when no related rows exist. Every aggregate accepts a constrained relationship
and join-row columns. One field can hold several computed aggregates at once.

`load` and `load_missing` attach relationships to models you already hold (`load` always queries
and replaces; `load_missing` skips what is already loaded, at every nesting level); `load_where`
(0.4.0) loads only the related rows matching a condition. `load`/`load_missing`/`load_count` and
the other aggregate loaders query each model's own connection when a list mixes models from
several connections (fixed in 0.4.0).
`load_count`, `load_exists`, `load_sum`, `load_max`, `load_min`, and `load_avg` mirror the `with_*`
methods, and also work on an already-loaded relationship field
(`user.posts.load_count(Post::comments)`). A count from `with_count` does not mark the
relationship loaded, so `load_missing` still loads the models.

Reading a loaded field dereferences to its value (`&User`, `&[Comment]`). Accessing an unloaded
one panics with the exact fix to add; guard with `is_loaded()` or read `try_loaded()` →
`Option<&T>`. A loaded relationship still answers `count()` and `exists()`; any other aggregate
that wasn't requested panics naming the call to add.

### Creating and updating related models

```rust
create!(post.comments() { body: "First!", user: &user }).await?;
let tag = create!(post.tags() { name: "Rust" }).await?;   // inserts the join row too
```

Relationship creates also take a fill struct (`create!(post.comments() { ..input })`) or a list.
`post.comments().create()` gives a pre-populated builder and `create_many([..])` inserts several
inside one transaction. `update!(post { user: &user })` reassigns a `#[belongs_to]` and refreshes
`post.user` in memory.

### Attaching and syncing join rows

```rust
post.tags().attach(&rust).await?;
post.tags().attach([&rust, &release]).await?;
post.tags().attach([1, 2]).await?;

let removed = post.tags().detach(&release).await?;
let changes = post.tags().sync(&input.tag_ids).await?;   // model::SyncChanges
post.tags().toggle([&rust, &release]).await?;

post.tags().attach((&rust, db::values! { pinned: true })).await?;
post.tags().update_join_row(&rust, db::values! { pinned: true }).await?;
```

`attach` takes a model, a key, or an array/`Vec`/slice of either. `attach_missing` (0.4.0) adds
only the links that aren't there yet and keeps existing ones (join-row values are written on new
rows and existing links for the keys you pass). `sync` attaches missing IDs and detaches links
omitted from the list; `toggle` flips each link. `attach_missing`, `sync`, and `toggle` return
`SyncChanges` with `attached`, `detached`, and `updated` keys. `attach`/`toggle` write extra
columns on new rows while `attach_missing` and `sync` also update them on existing rows.

### Join-row models

```rust
#[join_row(table = "role_user")]
pub struct Membership {
    pub level: String,
    pub expires_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

#[belongs_to_many]
pub roles: BelongsToMany<Role, Membership>,
```

The table defaults to the struct's snake case; field types, `#[column]`, `#[default]`, and
timestamps behave like model fields, and `#[join_row]` derives `Clone`, `Debug`, `Serialize`.
Loaded items are `model::Joined<Role, Membership>`, dereferencing to `Role` with the join columns
on `.join`. `#[join_row]` also generates typed columns usable in relationship queries,
constrained eager loads, `has_where`, `doesnt_have_where`, and `with_count`.

`user.roles().joined().query(..).paginate(15)` fetches roles with their join rows without
hydrating them; `find`/`find_or_fail` fetch one attached model with its row (`find` returns
`None` when unlinked), while `user.roles().get()` still returns plain `Role`s.

Write join columns with compile-time checks using `joined!`, including `..input` from a
`Sometimes` fill struct, or build them dynamically with `Membership::values()`:

```rust
user.roles().attach((&role, joined!(Membership { level, expires_at: laravel::now().plus(30.days()) }))).await?;
user.roles().sync([(1, joined!(Membership { level: "owner", expires_at: None }))]).await?;
user.roles().update_join_row(&role, joined!(Membership { ..input })).await?;
```

### Polymorphic relationships

```rust
#[morph]
pub enum Commentable { Post(Post), Video(Video) }

#[model]
pub struct Comment {
    pub id: i64,
    pub body: String,
    pub commentable_type: MorphType<Commentable>,
    pub commentable_id: i64,

    #[morph_to]
    pub commentable: MorphTo<Commentable>,
}
```

Create the columns with `table.morphs("commentable")` — a `commentable_type` string plus a
`commentable_id` big integer, indexed together. `uuid_morphs`/`ulid_morphs` and their `nullable_`
forms cover other key types. `#[morph_to]` reads both columns named after the field; wrap the
columns and the relationship in `Option` when the parent is optional.

The type column stores the model's morph name, defaulting to the struct's snake case (`post`,
`blog_post`). Override it with `#[model(morph = "clip")]`. `MorphType<Commentable>` only decodes
and writes names listed in the enum; all models in it must share a primary key type and have
distinct names.

The inverse points at the child's descriptor:

```rust
#[morph_many(Comment::commentable)]
pub comments: MorphMany<Comment>,
#[morph_one(Image::imageable, latest_of_many)]
pub latest_image: MorphOne<Option<Image>>,
```

These filter by the parent's morph type automatically, so a video's comments never appear under a
post sharing the same ID. `local_key` handles a non-default parent key.

Loading a `#[morph_to]` dereferences to the enum, so you `match` on it; a non-optional
`MorphTo<Commentable>` fails when the parent was deleted. `morph_with(Post::user)` and
`query::<Post>(|posts| ..)` eager-load and constrain per variant, `load`/`load_missing` accept the
same descriptors, and `comment.commentable().first()` fetches one parent on demand.
`with_count` on a `#[morph_to]` fails to compile — use `has`.

Filtering by parent type: `has(Comment::commentable)` matches comments whose parent exists,
`of::<Post>()` narrows to one type for `has_where`/`doesnt_have_where`/`exists_where`,
`Comment::commentable.is(&post)` matches a specific instance (both type and ID), and
`Comment::commentable_type.eq(MorphType::of::<Video>())` filters by type alone.

Writing: `create!(post.comments() { body: ".." })` fills both columns, assigning a model to the
`#[morph_to]` field works in `create!` and `update!` and hydrates the field immediately, nested
creation populates `post.comments` and each `commentable`, and a `create!` builder or factory may
be passed to the field to insert the parent in the same transaction.

Many-to-many polymorphic: `table.morphs("taggable")` on the join table, a join row holding
`MorphKey<Taggable>` (which bundles `taggable_type` + `taggable_id` and exposes `morph()` and
`key()`), `#[morphed_by_many(Tagging::taggable)]` on the tag, and
`#[morph_to_many(Tagging::taggable)]` on each taggable. Every query and write is scoped by
`taggable_type`, so syncing a video's tags never touches a post's. Declaring
`MorphToMany<Tag, Tagging>` exposes `.join`; `MorphToMany<Tag>` yields plain tags.

### Serializing relationships

Loaded relationships serialize under their field names; unloaded ones are omitted. Related models
follow the same `#[serde(skip)]`/`rename_all` rules, and aggregate keys use suffixes
`_count`, `_exists`, `_sum_<column>`, `_max_<column>` (`posts_count`, `posts_sum_votes`).
`without_relations()` returns a copy with columns only. Join rows nest under `join`, and a loaded
`#[morph_to]` serializes as the underlying model with no enum wrapper — `commentable_type` says
which one. A join row's `MorphKey` serializes as `{"type": "post", "id": 1}`.

## Queries

### Introduction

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

Laravel generates the SQL for the active driver, binds every value as a parameter, and runs it
across PostgreSQL, MySQL, MariaDB, and SQLite using the same connections, replicas, and
transactions as raw queries. Models build on this builder, so everything below applies to model
queries too.

A query is an ordinary value — cloneable, storable, and reusable; nothing executes until
awaited, and running it only borrows, so one query can count and then fetch:

```rust
let active = db::table("users").filter(col("active").eq(true));

let total = active.count().await?;
let users: Vec<User> = active.order_by("id").limit(20).get().await?;
```

### Retrieving rows

| Method | Returns |
|---|---|
| `get::<T>()` | `Vec<T>` |
| `first::<T>()` | `Option<T>` |
| `first_or_fail::<T>()` | The first row, or `404` when none matches (0.4.0) |
| `find::<T>(id)` | `Option<T>` |
| `find_or_fail::<T>(id)` | The row by id, or `404` when missing (0.4.0) |
| `sole::<T>()` | The only row — 404 if none, 500 if several |
| `value::<T>(column)` | One column of the first row |
| `pluck::<T>(column)` | One column of every row |
| `exists()` | `bool` |

Specify the row type with an annotation or turbofish (`first::<User>()`). Since 0.4.0
`first_or_fail()`/`find_or_fail(id)` turn a missing row into a `404`; `.or_abort(404)?` still works.
Tuples decode selected columns in order: `get::<(String, String)>()`.

Aggregates: `count()` → `u64`, `avg(column)` → `Option<f64>`, and `min`/`max`/`sum` generic over
the decoded type returning `Option<T>`. A `sum` of integers decodes into `i64` or `Decimal`, a sum
of decimals into `Decimal`. Count distinct values with `col("user_id").count_distinct()`.

Chunking: `chunk_by_id::<T>(size, "id")` streams pages ordered by a unique non-null key (integer,
UUID, ULID, or string since 0.4.0), each starting after the previous page's last key, so the loop
may update or delete as it goes (the query must select the key column; pass `col("id").desc()` to
walk backwards; a page ending with a `NULL` key errors). `lazy_by_id` yields one row at a time from the same pages. `chunk(size)` pages with limit/offset instead and needs an
`order_by` — use it only when the loop doesn't change which rows match. `cursor` streams every
row of one query and holds its connection until the stream ends.

### Select statements

`select([..])` (with optional `as` aliases), `add_select([..])`, and `distinct()`:

```rust
let users = db::table("users")
    .select(["id", "users.name as author"])
    .add_select(["email"])
    .distinct();

let totals = db::table("orders")
    .select(("user_id", col("total").sum().alias("lifetime_total")))
    .group_by(["user_id"]);
```

An array holds one type; pass a tuple to mix names and expressions.

### Conditions

```rust
db::table("users").filter(col("votes").ge(100));
```

| Method | SQL |
|---|---|
| `eq`, `ne` | `=`, `<>` |
| `lt`, `le`, `gt`, `ge` | `<`, `<=`, `>`, `>=` |
| `like` | `like`, or `ilike` on PostgreSQL |
| `starts_with`, `ends_with`, `contains` | `like` with `%` and `_` escaped automatically |
| `like_case_sensitive` | `like`, or `glob` on SQLite |
| `is_in`, `is_not_in` | `in (...)`, `not in (...)` |
| `is_null`, `is_not_null` | `is null`, `is not null` |
| `between` | `between ... and ...` |

The argument of a comparison is a value, so a string is a bound parameter; wrap the other column
in `col` to compare two columns (`col("updated_at").gt(col("created_at"))`). `like` matches a
pattern ignoring case per the database's default settings; use `starts_with`/`ends_with`/`contains`
for literal matching against user input since they escape `%`, `_`, and `\`.
`like_case_sensitive` distinguishes `SUMMER25` from `summer25` on every database, though on SQLite
its pattern must be a value, not a column.

`col("team_id").ne(2)` leaves out `NULL` rows; `is_distinct_from` treats `NULL` as a value of its
own. For database-specific operators, pass a raw condition:
`filter(db::raw!("email ~* {pattern}"))`.

Combine with `&`, `|`, `!` — precedence matches SQL, so `a & b | c` is `(a and b) or c`.
Multiple `filter` calls are ANDed and each is parenthesised, so an `|` inside one call can never
bypass another call's constraints. A condition is a value, so you may name it, pass it, or build
it in a loop; `db::any` and `db::all` combine lists, and `filter` skips `None`. Note `db::any` of
no conditions matches no rows while `db::all` of none matches every row.

Since 0.4.0 optional filters skip missing values: `eq_if_some(value)` and `contains_if_some(value)`
return `None` (skipped by `filter`) when the value is `None`, and `db::any_present([..])` joins
conditions with `or` and skips the whole group when none apply:

```rust
let users = db::table("users")
    .filter(col("role").eq_if_some(search.role))
    .filter(db::any_present([
        col("name").contains_if_some(search.name),
        col("email").contains_if_some(search.email),
    ]))
    .get()
    .await?;
```

`is_in`/`is_not_in` take an array, `Vec`, slice, or a reference; an empty `is_in` matches no rows
and an empty `is_not_in` every row. `between` is inclusive and its bounds may be values or
columns.

Subqueries: pass a query to `is_in`, or a scalar subquery anywhere a value is expected. Wrap a
subquery or plain value on the left side with `db::expr`. Name a subquery column with `alias` and
append it with `add_select`; sort by one with `order_by(subquery.desc())`; `db::exists(query)`
matches rows where the subquery returns at least one row, referencing outer columns with `col`:

```rust
let feed = db::table("posts").filter(col("user_id").is_in(following));
let pro_users = db::table("users").filter(db::expr(plan).eq("Pro"));
let users = db::table("users").select(("name", posts.alias("posts_count")));
let customers = db::table("users")
    .filter(db::exists(db::table("orders").filter(col("orders.user_id").eq(col("users.id")))));
```

JSON columns: `->` reads inside a JSON document and `[n]` an array element
(`col("options->languages[0]")`). Compare with the type the document holds — on SQLite
`col("options->size").eq("3")` doesn't match `{"size": 3}`. `json_contains`, `json_has_key`, and
`json_length` query arrays and keys, and the first two may be negated with `!`. PostgreSQL, MySQL,
and MariaDB also match partial objects with `json_contains(json!({..}))`; SQLite supports only
values and arrays of values. A selected JSON path decodes into a `String` when it holds text —
PostgreSQL, MySQL, and MariaDB return extracted numbers and booleans as text while SQLite returns
numbers, so compare non-text JSON values in a condition rather than selecting them.

Dates: extract with `date`, `time`, `year`, `month`, `day` (`col("created_at").year().eq(2026)`).
`is_past`/`is_future` compare with `laravel::now()`; `is_today`/`is_before_today`/`is_after_today`
compare the date with today. Negate to include the present
(`!col("starts_at").is_future()`), but `NULL` rows are excluded even when negated. These helpers
evaluate against the application clock in UTC when the condition is built — for a user's
timezone, query the range between the start and end of their day instead.

Full-text search: `db::search(columns, terms)` matches rows whose columns contain the terms as
words, on PostgreSQL, MySQL, and MariaDB, and needs a full-text index on exactly those columns
(`table.full_text(["title", "body"])`). It does not sort — pass the same search to `order_by`:

| Method | Database | Effect |
|---|---|---|
| `websearch()` | PostgreSQL | Search-engine syntax: quotes, `or`, `-` to exclude |
| `phrase()` | PostgreSQL | Words next to each other, in order |
| `language(name)` | PostgreSQL | Text search configuration (`english` by default) |
| `boolean()` | MySQL, MariaDB | `+` required, `-` excluded, `*` prefix |
| `expanded()` | MySQL, MariaDB | Expand with words from the best matches |
| `relevance()` | PostgreSQL, MySQL, MariaDB | Relevance score as a selectable expression |

A query using another database's method fails when it runs. PostgreSQL stems words; MySQL doesn't.
MySQL's `boolean()` errors on input like `taylor@example.com` or `C++` — use it only for terms your
application writes.

Vector similarity (PostgreSQL with `pgvector`, or MariaDB 11.7+). With the `ai` feature, pass a
plain string and Laravel generates (and caches) the embedding: store with
`db::vector("Napa Valley has great wine.")` and query with
`similar_to(column, "best wineries in Napa Valley", min_similarity)`, which orders the closest
matches first (cosine similarity, -1 to 1). Without `ai`, pass a vector (`Vec<f32>`, `&[f32]`,
`db::Vector`, `ai::Embedding`) instead. The embedding must match the column's dimensions.
`col("embedding").cosine_distance(target)` accepts a string or a vector and returns an expression
you may select, filter, and order by; `db::Vector` decodes a stored vector. See
`references/ai-sdk.md` for generating, caching, and querying embeddings.

### Ordering, grouping, limit, offset

`order_by` takes a column name (ascending) or a `col` expression with `.asc()`/`.desc()`, and
chaining adds tie-breakers. `latest`/`oldest` sort by a date column and also accept column
expressions and raw SQL — `latest(db::raw!("coalesce(last_reply_at, created_at)"))` sorts threads
by most recent reply with a fallback.

`in_order_of(column, values)` sorts by a value's position in the list, with unlisted values last;
values may be strings, numbers, or enums deriving `Enum`. `db::random()` sorts randomly.
`unordered()` removes existing `order_by` clauses, optionally before applying a new one.

`group_by` and `having` group results and filter groups; repeat the aggregate expression in
`having` rather than its alias, because PostgreSQL doesn't allow aliases in `HAVING`:

```rust
let busy_days = db::table("orders")
    .select((col("created_at").date().alias("day"), col("*").count().alias("orders")))
    .group_by([col("created_at").date()])
    .having(col("*").count().gt(100));
```

`for_page(page, per_page)` sets limit and offset at once from 1-based page numbers:
`db::table("users").order_by("id").for_page(3, 15); // limit 15 offset 30`. Since 0.4.0
`without_limit()` and `without_offset()` remove a limit or offset the query already carries.

### Conditional clauses

`when(condition, closure)` applies clauses when a boolean is true; `when_some(option, closure)`
when an `Option` holds a value (the closure receives it):

```rust
let users = db::table("users")
    .when(only_verified, |query| query.filter(!col("email_verified_at").is_null()))
    .when_some(per_page, |query, per_page| query.limit(per_page));
```

Shared constraints belong in a helper that takes and returns a `db::Builder`:

```rust
fn published(query: db::Builder) -> db::Builder {
    query.filter(col("published").eq(true) & !col("published_at").is_null())
}

let posts = published(db::table("posts")).latest("published_at").limit(10);
```

### Joins

`join`, `left_join`, and `right_join` take a table name (with an optional alias) and a condition
built with the same API as `filter`:

```rust
let lines = db::table("orders as o")
    .join("users as u", col("u.id").eq(col("o.user_id")))
    .left_join("refunds as r", col("r.order_id").eq(col("o.id")) & col("r.status").eq("approved"))
    .select(["o.id", "u.email", "r.amount as refunded"]);
```

`cross_join("colors")` produces a Cartesian product with no condition. Join a subquery by aliasing
it with `db::sub`, which you may also pass to `db::table` to query a derived table directly:

```rust
let latest = db::table("posts")
    .select(("user_id", col("created_at").max().alias("last_posted_at")))
    .group_by(["user_id"]);

let authors = db::table("users")
    .join(db::sub(latest, "latest"), col("latest.user_id").eq(col("users.id")))
    .select(["users.name", "latest.last_posted_at"]);
```

### Unions

`db::union` removes duplicates and `db::union_all` keeps all rows; clauses chained onto the union
apply to the combined result. Each query may carry its own ordering and limit, the queries must
select the same number of columns, and combining model queries returns models:

```rust
let users = db::union([no_first_name, no_last_name]).order_by("id");
let extremes = db::union_all([largest, smallest]);
```

### Raw expressions

`db::raw!` embeds raw SQL while binding Rust variables with `{name}` (or spreading a list with
`{...name}`), and may be passed wherever the builder expects a condition, value, selected column,
ordering, or table:

```rust
let ranked = db::table("players")
    .select(["name"])
    .add_select([db::raw!("rank() over (order by score desc)").alias("position")])
    .filter(db::raw!("score * {multiplier} > {minimum}"))
    .filter(db::raw!("season in ({...seasons})"))
    .order_by(db::raw!("score * {multiplier}").desc());
```

Raw orderings sort ascending by default, so chain `.desc()` instead of writing `DESC` inside the
SQL. Raw conditions combine with `&`, `|`, `!`. To build SQL dynamically at runtime, wrap the
string in `AssertSqlSafe` after verifying it holds no untrusted input — Laravel embeds it verbatim
with no bindings:

```rust
use laravel::db::AssertSqlSafe;

db::table("posts").select([db::raw!(AssertSqlSafe(format!("{function}(created_at)"))).alias("at")]);
```

Captures in `db::raw!` also accept query expressions — columns, conditions, subqueries, and other
raw fragments — not only bound values. Accept `impl db::IntoExpr`, convert each argument with
`into_expr()`, and embed it; Laravel quotes column identifiers, binds values as parameters, and
updates table aliases automatically, whether you pass `col(...)` or a typed model column:

```rust
use laravel::db::{self, Condition, IntoExpr, col};

pub fn intersects(left: impl IntoExpr, right: impl IntoExpr) -> Condition {
    let (left, right) = (left.into_expr(), right.into_expr());

    db::raw!("st_intersects({left}, {right})").into()
}

let nearby = db::table("stores")
    .filter(intersects(col("stores.location"), delivery_zone))
    .get()
    .await?;

let nearby = Store::query()
    .filter(intersects(Store::location, delivery_zone))
    .get()
    .await?;
```

### Inserts

Use `insert` with `db::values!`, writing each column as a `column: value` pair (quote a key that
isn't a valid Rust identifier). It returns the number of inserted rows; pass an array or `Vec` of
rows with the same columns to insert several in one statement:

```rust
db::table("users")
    .insert(values! { name: "Taylor", email: "taylor@example.com", votes: 0 })
    .await?;

let rows: Vec<_> = emails.iter().map(|email| values! { email: *email, subscribed: true }).collect();
db::table("subscribers").insert(rows).await?;
```

Each value is a bound parameter, so very large batches can hit the parameter limit (65,535 on
PostgreSQL and MySQL, 32,766 on SQLite) — chunk (`emails.chunks(1_000)`) and insert per chunk.

`insert_get_id(values! { .. }, "id")` inserts and returns the generated key (on MySQL the column
must be the auto-increment column). `insert_or_ignore([..])` skips rows that would violate a
unique constraint, but may suppress other errors — MySQL can substitute a default for an invalid
value — so use `insert` when invalid input must fail. `insert_using([columns], subquery)` inserts
rows from another query, matching the target columns to the subquery's selected columns in order.

Upserts: `upsert(rows, unique_columns, update_columns)`. The identifying columns must have a
unique index. When an incoming row conflicts with an existing row on another unique index,
`upsert` fails with a unique violation (since 0.6.0 — MySQL and MariaDB previously updated the
other row). To compute values from the existing row, pass `values!` as the third argument and
reference incoming values with `db::excluded(column)`, qualifying existing columns with the table
name:

```rust
db::table("page_views")
    .upsert(
        values! { path: "/", views: 1 },
        ["path"],
        values! { views: col("page_views.views") + db::excluded("views") },
    )
    .await?;
```

### Updates and deletes

`update(values! { .. })` returns the affected count and accepts literals or column expressions;
`increment`/`decrement` handle counters. Update one JSON key with arrow notation (the parent key
must already exist), and use `update_or_insert(lookup, values)` for upsert-by-hand — it checks
before writing, so two concurrent requests may both insert; prefer `upsert` for atomic handling.

```rust
db::table("users").filter(col("id").eq(1)).update(values! { votes: col("votes") + 1, name: "Taylor" }).await?;
db::table("users").filter(col("id").eq(1)).increment("votes", 5).await?;
db::table("users").filter(col("id").eq(1)).update(values! { "options->theme": "dark" }).await?;
```

Table-level updates and deletes cannot include joins, `having`, unions, ordering, or limits — filter
by a subquery instead (`col("id").is_in(db::table(..))`). Model queries wrap the query in a
subquery for you, so they support joins, ordering, and limits directly.

When each row needs a different value from another table or query, `update_from(source, condition,
values! { .. })` updates every row in one statement — pass the source of the values, the condition
that pairs its rows with the table's rows, and the values to set:

```rust
use laravel::db::{self, col, values};

let returned = db::table("returns")
    .select(("product_id", col("quantity").sum().alias("quantity")))
    .filter(col("processed_at").is_null())
    .group_by(["product_id"]);

db::table("products")
    .update_from(
        db::sub(returned, "returned"),
        col("returned.product_id").eq(col("products.id")),
        values! { stock: col("products.stock") + col("returned.quantity") },
    )
    .await?;
```

Rows without a matching source row keep their values. Qualify each column you read with its table
(`products.stock`), and group the source first when it could have more than one row per updated
row. A raw source also works (on PostgreSQL, `unnest(array[{...ids}]::bigint[],
array[{...counts}]::bigint[]) as counted (id, stock)`). Model queries provide `update_from` too,
and it sets the model's `updated_at` timestamp.

`delete()` returns the deleted count. `truncate()` empties the whole table and resets the
auto-increment counter, and errors instead of running when the query has a filter, join, `having`,
order, limit, or offset. On PostgreSQL it also truncates tables with foreign keys referencing the
target; on SQLite it deletes and resets in one transaction, so `before_starting_transaction` guards
apply.

### Connections, transactions, locking

`connection("reporting")` runs a query on another configured connection. Inside a
`db::transaction` callback every query on that connection joins the transaction automatically.
`use_write_connection()` forces one query onto the primary when replicas are configured.

```rust
db::transaction(async |tx| {
    db::table("accounts").filter(col("id").eq(1)).decrement("balance", 25).await?;
    db::table("accounts").filter(col("id").eq(2)).increment("balance", 25).await?;

    Ok(())
})
.await?;
```

Pessimistic locking, inside a transaction: `lock_for_update()` blocks other transactions from
modifying or locking the selected rows until yours ends, and `shared_lock()` allows other reads
while preventing modifications. Locking queries always run against the primary. `skip_locked()`
omits rows locked by others and `no_wait()` fails immediately — on MySQL both need 8.0+, on
MariaDB `skip_locked` needs 10.6+. SQLite has no row-level locks but allows one writer, so retry
contested transactions with `db::transaction_with_attempts`.

When a query joins other tables, a lock covers the rows of every table it reads; call
`lock_only(["o"])` with a table's name or alias to lock just that one. On MySQL `lock_only`
requires 8.0+, and MariaDB locks every table's rows regardless. On PostgreSQL, `lock_for_update`
also makes other transactions wait before inserting a row whose foreign key references the locked
row; use `lock_for_no_key_update()` when you won't change the locked row's key or delete it (on
MySQL and MariaDB it works like `lock_for_update`):

```rust
let status: Option<String> = db::table("orders as o")
    .join("customers as c", col("c.id").eq(col("o.customer_id")))
    .filter(col("o.id").eq(42) & col("c.active").eq(true))
    .lock_for_update()
    .lock_only(["o"])
    .value("o.status")
    .await?;
```

### Debugging

`to_sql()` returns the SQL and bound parameters without executing:

```rust
let sql = db::table("users").filter(col("votes").gt(100)).to_sql()?;

assert_eq!(sql.text(), r#"select * from "users" where "votes" > $1"#); // On PostgreSQL.
```

Every executed query is also dispatched to your query listeners (`db::listen`).

## Schema

### Tables

`create(name, |table| { .. })` defines columns, indexes, and constraints; `alter(name, |table| { .. })`
adds columns and modifies existing ones (`rename_column`, `drop_column`). Each schema operation runs
when awaited, so call `tx.schema()` again per statement; `to_sql()` instead of awaiting inspects
the SQL.

```rust
tx.schema().create("posts", |table| {
    table.id();
    table.foreign_id("user_id").constrained().cascade_on_delete();
    table.string("title");
    table.string("slug").unique();
    table.text("body").nullable();
    table.timestamp("published_at").nullable();
    table.timestamps();

    table.index(["user_id", "published_at"]);
})
.await
```

`rename(old, new)`, `drop(name)` (errors if missing), and `drop_if_exists(name)` (silent) manage
whole tables. Renaming a table does **not** rename its indexes or foreign keys, so reference the
original names when dropping them later. SQLite rebuilds the table automatically for alterations
it cannot do in place, such as a column type change or a new foreign key, preserving rows and
indexes.

Table options, honored by MySQL and MariaDB (others ignore what they don't support):

| Method | Effect |
|---|---|
| `table.temporary()` | A temporary table only this session sees |
| `table.engine("InnoDB")` | MySQL/MariaDB storage engine |
| `table.charset("utf8mb4")` | MySQL/MariaDB default character set |
| `table.collation("utf8mb4_unicode_ci")` | MySQL/MariaDB default collation |
| `table.comment("Blog posts")` | A comment on PostgreSQL, MySQL, MariaDB; works in `alter` too |

### Column types

| Method | Column |
|---|---|
| `id()` | Auto-incrementing big integer primary key named `id` |
| `increments`, `big_increments`, `medium_increments`, `small_increments`, `tiny_increments` | Auto-incrementing integer primary key of that size |
| `integer`, `big_integer`, `medium_integer`, `small_integer`, `tiny_integer` | Integer of that size |
| `float`, `double` | Floating-point number |
| `decimal(name, total, places)` | Exact decimal with `total` digits, `places` after the point |
| `boolean` | Boolean |
| `char`, `string` | Text up to 255 characters; set another length with `.length(n)` |
| `tiny_text`, `text`, `medium_text`, `long_text` | Longer text; only MySQL/MariaDB distinguish sizes |
| `enumeration(name, ["draft", "published"])` | Text restricted to the listed values |
| `set(name, values)` | A MySQL/MariaDB `set` |
| `json`, `jsonb` | JSON document; only PostgreSQL distinguishes `jsonb` |
| `date`, `time`, `time_tz` | Calendar date or time of day; only PostgreSQL stores `time_tz`'s zone, and Laravel reads the value as its time in UTC |
| `date_time` | Wall-clock date and time without a zone |
| `timestamp` | A moment in time, written in UTC |
| `timestamps()` | Nullable `created_at` and `updated_at` |
| `soft_deletes()` | Nullable `deleted_at` |
| `timestamp_tz`, `timestamps_tz()`, `soft_deletes_tz()` | Time zone-aware timestamps (0.4.0): `timestamp with time zone` on PostgreSQL, same as `timestamp` elsewhere |
| `year` | A year |
| `binary` | Binary data |
| `uuid`, `ulid` | A UUID or ULID |
| `foreign_id`, `foreign_uuid`, `foreign_ulid` | Another table's key, ready for a foreign key |
| `ip_address` | IPv4 or IPv6 address: `inet` on PostgreSQL, text on other databases |
| `mac_address` | A MAC address, stored as text |
| `geometry`, `geography` | Spatial value; PostgreSQL needs PostGIS |
| `vector(name, dimensions)` | Fixed-length embedding |
| `morphs`, `uuid_morphs`, `ulid_morphs`, and their `nullable_` forms | `{name}_type` and `{name}_id`, indexed together |
| `remember_token()` | Nullable `remember_token` of 100 characters |
| `raw_column(name, "ltree")` | Any other type your database supports, written as SQL; define a Rust type to read it (see Custom database types below) |

Rust mappings: integers → `i64`/smaller, `float`/`double` → `f64`, `decimal` → `Decimal`,
`boolean` → `bool`, text types/`enumeration`/`set`/`mac_address` → `String`, `json`/`jsonb` →
`serde_json::Value` or `db::Json<T>`, `date` → `civil::Date`, `time`/`time_tz` → `civil::Time`,
timestamps and other date/time types → `Timestamp` (or `civil::DateTime` for wall-clock), `year` →
`i32`, `binary` → `Vec<u8>`, `uuid` → `str::Uuid`, `ulid` → `str::Ulid`, `ip_address` →
`std::net::IpAddr`, `vector` → `db::Vector`. A `.nullable()` column maps to `Option<T>`.

On PostgreSQL `table.ip_address(..)` creates an `inet` column since 0.6.0 (it was `varchar(45)`);
existing columns don't change, and `IpAddr` fields read both types. A `String` field cannot read an
`inet` column — it fails on any database migrated from scratch — so use `std::net::IpAddr` or keep
the column as `table.string("ip_address").length(45)`.

### Custom database types

Your database may have column types Laravel has no Rust type for, especially PostgreSQL
extensions such as `ltree`. Create the column with `raw_column(name, "type")`, which takes the
column's type as SQL:

```rust
tx.query("CREATE EXTENSION IF NOT EXISTS ltree").statement().await?;

tx.schema()
    .create("categories", |table| {
        table.id();
        table.string("name");
        table.raw_column("path", "ltree").unique();
    })
    .await?;
```

Then define a Rust type and implement `db::Decode`. `row.raw(index)` returns the column's `bytes`
and `type_name` so you can reject another type; PostgreSQL sends each type in its own binary
format (an `ltree` is version `1` followed by the path's text):

```rust
use laravel::db::{Decode, Row, Value};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct CategoryPath(pub String);

impl Decode for CategoryPath {
    fn decode(row: &Row, index: usize) -> laravel::Result<Self> {
        let column = row.raw(index)?;

        match (column.type_name, column.bytes) {
            ("ltree", [1, path @ ..]) => {
                Ok(Self(std::str::from_utf8(path)?.to_owned()))
            }
            (name, _) => Err(laravel::Error::msg(format!(
                "can't read `{name}` as a category path"
            ))),
        }
    }
}
```

Convert it into a `db::Value` to save it and use it in conditions — PostgreSQL converts text to
the column's type, so return the value as you would write it in SQL:

```rust
impl From<&CategoryPath> for Value<'_> {
    fn from(path: &CategoryPath) -> Self {
        path.0.clone().into()
    }
}

impl From<CategoryPath> for Value<'_> {
    fn from(path: CategoryPath) -> Self {
        path.0.into()
    }
}
```

The type now works as a model field (`Category::first_where(Category::path.eq(science))`) or a
`db::FromRow` field. For a nullable column implement `db::Nullable` too, so an
`Option<CategoryPath>` can be saved (`fn null() -> Value<'static> { Value::Text(None) }`).

### Column modifiers

Columns are `NOT NULL` by default.

| Modifier | Effect |
|---|---|
| `.nullable()` | Allows NULL |
| `.default(value)` | Default when omitted on insert |
| `.use_current()` | Defaults a date or time column to the current time |
| `.use_current_on_update()` | MySQL/MariaDB: set to the current time whenever the row changes |
| `.stored_as(expr)`, `.virtual_as(expr)` | Generated column |
| `.unsigned()` | Unsigned integer on MySQL/MariaDB |
| `.auto_increment()` | Auto-incrementing, which also makes it the primary key |
| `.starting_value(1000)` | First value of an auto-increment column on PostgreSQL, MySQL, MariaDB |
| `.length(n)` | Length of a `string`, `char`, or `binary` column |
| `.precision(n)` | Fractional seconds of a time column, or the bits of a float |
| `.comment(text)` | Comment on PostgreSQL, MySQL, MariaDB |
| `.charset(name)`, `.collation(name)` | Text column character set/collation on MySQL/MariaDB |
| `.after(column)`, `.first()` | Place a new column on MySQL/MariaDB |
| `.invisible()` | Leave the column out of `select *` on MySQL/MariaDB |
| `.instant()`, `.lock(Lock::None)` | Alter large tables without copying rows or blocking writes |
| `.primary()`, `.unique()`, `.index()`, `.full_text()`, `.spatial_index()` | Index on the column |

`table.after("password", |table| { .. })` places several new columns in order on MySQL/MariaDB.

Defaults accept a literal (escaped for the active database) or a raw expression emitted verbatim:

```rust
table.string("status").default("scheduled");
table.json("movies").default("[]");
table.date("booked_on").default(db::raw!("current_date"));
```

A model reads a column's database default when its field is marked `#[default]`.

Generated columns derive from other columns of the same row:
`table.integer("total").stored_as(col("price") * col("quantity"))`. `stored_as` computes and
persists on insert and update; `virtual_as` computes on read and needs PostgreSQL 18 or later.

`.change()` replaces a column's **full** definition, so repeat every modifier it should keep —
omitting `.nullable()` makes the column `NOT NULL` again. On PostgreSQL, chain `.using(..)` when a
type change needs an explicit cast: `table.date("birthday").change().using(db::raw!("birthday::date"))`.

### Renaming and dropping columns

`rename_column(old, new)` and `drop_column(name)` inside `alter`; `drop_column` takes a single name
or a list. When you drop a column from a composite index, MySQL and MariaDB can keep the index on
the remaining columns — drop the index first to remove it everywhere. `drop_timestamps`,
`drop_soft_deletes`, `drop_remember_token`, and `drop_morphs` remove the columns their helpers
created.

### Indexes

Attach an index with a column modifier or define a composite index on the blueprint:

| Method | Index |
|---|---|
| `primary(columns)` | The primary key |
| `unique(columns)` | Unique index |
| `index(columns)` | Index |
| `full_text(columns)` | Full-text index for `db::search`, on PostgreSQL, MySQL, MariaDB |
| `spatial_index(columns)` | Spatial index, except on SQLite |
| `vector_index(column)` | Cosine-distance index for vector columns |

Names follow `{table}_{columns}_{kind}` (`users_email_unique`,
`users_team_id_created_at_index`); override with `.name("users_team_email_unique")`. Choose an
algorithm with `.algorithm("gin")` (for a PostgreSQL `jsonb` column, for example). On PostgreSQL a
full-text index uses the `english` configuration by default — chain `.language("simple")` and pass
the same language to `db::search` so queries can use it.

Drop by explicit name or by indexed columns so Laravel derives the conventional name:

```rust
tx.schema().alter("users", |table| {
    table.drop_unique(["email"]);
    table.drop_index("users_team_id_created_at_index");
    table.rename_index("users_name_index", "users_display_name_index");
})
.await?;
```

Also available: `drop_full_text`, `drop_spatial_index`, `drop_vector_index`, and `drop_primary()`
(no arguments — a table has one primary key).

### Foreign keys

`constrained()` infers the referenced table from the column name, so `user_id` references `id` on
`users` — following the 0.6.0 plural rules, so an irregular table name may need an explicit
`references("feedbacks")` instead. Use `references` for an explicit table, `.column(..)` for a
column other than `id`, or `foreign` for composite keys. Chain column modifiers such as
`.nullable()` **before** `constrained`/`references`, since those transition the builder to the
constraint:

```rust
table.foreign_id("author_id").nullable().references("users").null_on_delete();
table.foreign_uuid("team_uuid").references("teams").column("uuid");
table.foreign(["order_number"]).references("orders", ["number"]).cascade_on_update();
```

| Method | Effect |
|---|---|
| `cascade_on_delete()`, `cascade_on_update()` | Deletes the row, or changes its key |
| `restrict_on_delete()`, `restrict_on_update()` | Refuses the change |
| `null_on_delete()`, `null_on_update()` | Sets the key to NULL |
| `no_action_on_delete()`, `no_action_on_update()` | Refuses the change, checked at the end of the statement |

Names follow `{table}_{columns}_foreign` (`posts_user_id_foreign`); override with `.name(..)`.
Drop by name, by columns, or drop the constraint and its column together:

```rust
table.drop_foreign("posts_user_id_foreign");
table.drop_foreign(["user_id"]);
table.drop_constrained_foreign_id("author_id");
```

`without_foreign_key_constraints(async |_| { .. })` runs a callback inside a transaction with
foreign key checks disabled and restores them when it finishes, even on error — call it on a
connection's schema. On PostgreSQL and SQLite all references must be valid again before the commit;
SQLite verifies every reference at commit time while PostgreSQL only defers foreign keys created
with `.deferrable()`.

### Check constraints

`table.check(name, condition)` enforces a condition on every row written, using the query-builder
condition API; `table.drop_check("products_price_check")` removes it.

```rust
table.decimal("price", 8, 2);
table.check("products_price_check", col("price").ge(0));
```

### Vector columns

Supported on PostgreSQL (with `pgvector`) and MariaDB 11.7+. On PostgreSQL call
`tx.schema().ensure_vector_extension().await?` once; MariaDB has built-in support:

```rust
if tx.driver() == Driver::Postgres {
    tx.schema().ensure_vector_extension().await?;
}

table.vector("embedding", 3).index();
```

`.index()` on a `vector` column creates a cosine-distance vector index (HNSW with
`vector_cosine_ops` on PostgreSQL, `VECTOR INDEX ... DISTANCE=cosine` on MariaDB). Inside `alter`,
call `table.vector_index("embedding")` rather than `table.index("embedding")`. MariaDB indexes at
most one vector column per table, and that column must be `NOT NULL`. With the `ai` feature the
column can be filled from a plain string (`db::vector("text")`, see `references/ai-sdk.md`).

### Changing large tables

On PostgreSQL, `.online()` emits `CREATE INDEX CONCURRENTLY` so writes continue. PostgreSQL forbids
concurrent index creation inside a transaction, so put it in a non-transactional migration that
accepts `&Connection`. Other databases ignore `.online()`.

On MySQL and MariaDB, `.instant()` adds, modifies, or drops a column by updating only table
metadata. `.lock(..)` on a column, index, or foreign key caps the locking level allowed:
`Lock::None` permits concurrent reads and writes, `Lock::Shared` concurrent reads. If the database
cannot do it under those constraints the statement fails instead of copying or locking the table.
Other databases ignore both.

```rust
use laravel::db::schema::Lock;

tx.schema().alter("orders", |table| {
    table.string("coupon").nullable().instant();
    table.index("coupon").lock(Lock::None);
})
.await?;
```

### Inspecting the schema

| Method | Returns |
|---|---|
| `has_table(table)` | Whether the table exists |
| `has_column(table, column)`, `has_columns(table, columns)` | Whether it has the column, or all of them |
| `has_index(table, index)`, `has_unique(table, index)` | Whether an index/unique index exists by name or columns |
| `has_view(view)` | Whether the view exists |
| `tables()`, `views()`, `types()` | The database's tables, views, and PostgreSQL types |
| `columns(table)`, `indexes(table)`, `foreign_keys(table)` | The table's columns, indexes, and foreign keys |

Type names and default expressions come back in each engine's native format.

## Migrations

Each migration is a Rust file in `database/migrations` whose `migrate` function changes the schema
with the schema builder or SQL. Laravel records each run in a `migrations` table, and migrations
compile into the binary, so a deployed server runs them without source files.

`make:migration create_posts_table` writes a file named after the current UTC time, inferring the
table and operation from the name: `create_posts`/`create_posts_table` scaffold a new table with
`id` and timestamps, and `add_slug_to_posts_table` scaffolds an `alter` by taking the table after
the final `_to_`, `_from_`, or `_in_`. Pass `--create=posts` for a new table or `--table=posts` for
an existing one when the name doesn't say.

```rust
// database/migrations/2026_10_27_143000_create_posts_table.rs
use laravel::db::Transaction;

pub async fn migrate(tx: &mut Transaction<'_>) -> laravel::Result<()> {
    tx.schema().create("posts", |table| {
        table.id();
        table.foreign_id("user_id").constrained().cascade_on_delete();
        table.string("title");
        table.timestamps();
    })
    .await
}
```

Accepting `&mut Transaction<'_>` wraps the migration and its `migrations` entry in one transaction,
so on PostgreSQL and SQLite a failure rolls back cleanly and any query on that connection joins
the transaction. MySQL and MariaDB implicitly commit on DDL, so keep each table change in its own
file there.

Framework tables ship as macros, each defining and running `migrate` in a transaction:
`laravel::auth::tokens_table!()` (personal access tokens, new in 0.6.0),
`laravel::cache::tables!()` (`cache`, `cache_locks`), `laravel::feature::table!()` (`features`),
`laravel::queue::tables!()` (`jobs`, `failed_jobs`, `job_batches`, `job_batch_jobs`),
`laravel::session::table!()` (`sessions`), `laravel::workflow::tables!()` (five `workflow_*`
tables). To change one later, replace the macro with the migration its guide shows — a migration
that has already run won't run again.

Migrations are forward-only: there is no `down` and no rollback command. Undo a change by writing
a new forward migration (for example, `table.drop_column("published_at")` inside `alter`). Laravel
tracks each migration by filename without `.rs`, so never edit or rename one that has run in a
shared or production environment — an edited migration won't run again and a renamed one runs
twice. Before launch you may edit it and rebuild with `migrate:fresh`.

To opt out of the automatic transaction, accept `&Connection` instead — needed for statements like
a PostgreSQL `online` concurrent index build, or for large backfills that commit in batches. Each
statement commits immediately and the migration is recorded when `migrate` returns `Ok(())`. A
failure leaves earlier statements applied and the next run starts the file from the top, so write
these to be idempotent (`IF EXISTS`).

```rust
use laravel::db::Connection;

pub async fn migrate(db: &Connection) -> laravel::Result<()> {
    db.query("DROP INDEX CONCURRENTLY IF EXISTS posts_slug_index").statement().await?;

    db.schema().alter("posts", |table| {
        table.index("slug").online();
    })
    .await?;

    Ok(())
}
```

The schema builder translates portable definitions while raw SQL is sent as written, so branch on
`tx.driver()` for engine-specific SQL:

```rust
let sql = match tx.driver() {
    Driver::Postgres | Driver::Sqlite => "CREATE INDEX posts_published_at_index ON posts (published_at) WHERE published_at IS NOT NULL",
    Driver::MySql | Driver::MariaDb => "CREATE INDEX posts_published_at_index ON posts (published_at)",
};

tx.query(sql).statement().await?;
```

### Running migrations

`laravel migrate` creates the `migrations` table the first time and runs pending migrations in
name order. A failure stops the run and prints the database error with the SQL that caused it;
earlier migrations stay applied, so fix it and run `migrate` again.

On PostgreSQL, MySQL, and MariaDB, `migrate` and `migrate:fresh` prompt to create a missing
database (or `--force` to skip the prompt); the configured user needs permission. SQLite creates
the file when the URL ends in `?mode=rwc`.

`migrate:status` lists each migration, its batch, and whether it ran. `pending, out of order` marks
a pending migration with an earlier timestamp than one that already ran (still executed);
`ran, not registered` marks a row recorded in the database whose file is gone. Squashed migrations
are counted on one line below the list instead.

`migrate:fresh` drops every table and view — including ones created outside Laravel — and re-runs
all migrations, so never point it at a shared database. On PostgreSQL it also drops materialized
views, foreign tables, functions, procedures, aggregates, custom types (including enums), domains,
and sequences on the search path, leaving installed extensions intact. `--seed` runs the default
seeder afterwards and `--seeder=posts` a specific one.

`--database reporting` on `migrate`, `migrate:fresh`, or `migrate:status` targets another
connection, which also becomes the default for the command so raw `db::query!` calls inside
migrations follow it. `migrate` and `migrate:fresh` ask for confirmation whenever `APP_ENV` is
`production` or unset; `--force` runs without prompting (invoke your compiled binary directly on a
server). `migrate` takes no distributed lock, so run it from a single server or deployment step.

### Registering migrations

```rust
laravel::db::migrations!(fn migrations = "database/migrations");

pub fn configure() -> ApplicationBuilder {
    Application::configure()
        .with_migrations(migrations())
}
```

The `migrations!` macro reads the directory at compile time, embeds every `.rs` file directly
inside it, and defines the returning function. Subdirectories are not scanned. Cargo recompiles
when you edit a migration but does not notice new or deleted files, so `build.rs` must watch the
directory: `println!("cargo::rerun-if-changed=database/migrations");` — update both paths if you
move it.

Packages register their own migrations in the service provider's `register` with
`app.migrations().add(migrations());` (path relative to the package's `Cargo.toml`), and Laravel
runs them alongside your application's in filename order.

### Squashing migrations

`laravel schema:dump` writes `database/schema/<connection>-schema.sql` containing the tables,
indexes, and other objects followed by the recorded `migrations` rows. `--path` writes elsewhere
and `--without-migration-data` omits the rows; `--prune` deletes the `.rs` files in
`database/migrations` while leaving package migrations.

When migrating a database with no recorded migrations, Laravel executes the schema file first and
then any migrations added since the dump; `migrate:fresh` does the same after dropping tables.
`--schema-path` loads a different file and `--schema-only` loads the schema without running pending
migrations.

New applications embed the directory so a server running only the binary can still build a
database, and watch it in `build.rs`:

```rust
Application::configure()
    .with_migrations(migrations())
    .with_schema(laravel::db::schema!("database/schema"))

// build.rs
println!("cargo::rerun-if-changed=database/migrations");
println!("cargo::rerun-if-changed=database/schema");
```

If no embedded schema exists for a connection, Laravel reads
`database/schema/<connection>-schema.sql` from disk. Dump a schema for the test connection too
(`schema:dump --database=testing --prune`) and commit schema files to source control. Squashing
supports PostgreSQL, MySQL, MariaDB, and SQLite and uses the database's CLI client (`pg_dump` and
`psql`, `mysqldump` and `mysql`, or `sqlite3`) — install it wherever a schema is dumped or loaded,
including CI and production. In-memory SQLite test databases load the file directly without the
client.

### Testing migrations

Call `refresh_database` when building your test application so migrations run before each test.
Laravel caches the migrated schema and re-runs migrations whenever a migration file changes; with a
squashed schema it loads the schema file first and then the migrations that came after it.

## Seeding

A seeder is an async function annotated with `#[seeder]` that takes no parameters and returns
`laravel::Result<()>`; its function name is its CLI name. `db:seed` runs the seeder marked
`#[seeder(default)]`.

```rust
// database/seeders/mod.rs
use laravel::db::seeder;
use laravel::model::create;

#[seeder(default, without_events)]
pub async fn database() -> laravel::Result<()> {
    create!(User::factory() { name: "Test User", email: "test@example.com" }).await?;

    Ok(())
}
```

Inside a seeder you may use `create!`, the query builder, raw SQL, or factories, and seeders run in
your application context like console commands, so `config()`, `laravel::resolve`, and models are
available. Make repeatable seeders idempotent with `first_or_create`, `update_or_create`, or
`upsert`:

```rust
let roles = ["admin", "editor", "viewer"].map(|name| row!(Role { name }));

Role::upsert(roles, [Role::name], [Role::name]).await?;
```

When passing a factory to `first_or_create`, include the lookup columns in the factory attributes
too, or each run generates a fresh random value and inserts a duplicate. Required reference data
that requests depend on belongs in a migration instead, so it runs once per database.

New applications mount `database/seeders` as the `seeders` module in `src/lib.rs`
(`#[path = "../database/seeders/mod.rs"] pub mod seeders;`) and Laravel discovers every compiled
`#[seeder]` automatically, so adding one only needs its module declared and re-exported.

Seeders compose: call them in order from the default seeder, and each executes **at most once per
`db:seed` run**, even when several seeders call it — so `comments` may call `super::posts()` and
still work when run alone as `db:seed comments`. A helper that must run several times with
different arguments should be a plain `async fn`, not a `#[seeder]`.

`#[seeder(without_events)]` mutes model events for that seeder and every seeder it calls; hooks
still run, so values set in `creating` (slugs, for example) are still populated. The default
`database` seeder enables it out of the box.

### Running seeders

```shell
laravel db:seed
laravel db:seed posts
```

Each completed seeder prints with its execution time. Laravel wraps each invocation in a single
transaction, so a failure rolls everything back — except on MySQL and MariaDB, where `TRUNCATE` or
`CREATE TABLE` trigger an implicit commit and rows inserted before them are kept. When foreign keys
make ordering awkward, wrap the work in `without_foreign_key_constraints` (on PostgreSQL this only
applies to foreign keys created with `.deferrable()`).

`migrate:fresh --seed` rebuilds and seeds in one command, and `--seeder=posts` runs a specific
seeder; the `migrate` command accepts the same options. `--database=reporting` runs against another
connection, which becomes the default for the command so models and queries follow it.
`db:seed` prompts for confirmation in production; `--force` runs without prompting. To run seeders
inside tests (per test, before every test, or once per test database), see the testing guide's
section on seeding the database.

## Factories

A factory is a unit struct annotated with `#[factory(User)]`, which generates `User::factory()`.
Its `definition` method receives a `Faker` and returns the default attributes as a `create!`
expression; extra methods define reusable states.

```rust
#[factory(User)]
pub struct UserFactory;

impl UserFactory {
    fn definition(fake: &mut Faker) -> impl IntoCreate<User> {
        create!(User {
            name: fake.name(),
            email: fake.unique().email(),
            email_verified_at: laravel::now(),
            password: "password",
        })
    }

    pub fn unverified(self) -> Self {
        self.state(|user, _| user.email_verified_at(None::<Timestamp>))
    }
}
```

`User::factory().create()` produces the same create builder as `create!(User { .. })`, so hooks,
events, and nested creates all run, and each `create()` executes inside one transaction. Keep each
factory below its model struct and re-export it from `src/models/mod.rs` so a new required column
breaks compilation in the same file.

A definition must provide every required column without a database default. For a `#[belongs_to]`
relationship, assign another factory so each created post gets its own author
(`user: User::factory()`); the parent is inserted in the same transaction, and an override, `for_`,
or `has` skips the definition's factory entirely. `#[morph_to]` fields accept a factory too.

### States

Write each state as a method returning `Self` that calls `self.state(..)`, passing a closure that
receives the create builder and `Faker`:

```rust
impl PostFactory {
    pub fn published(self) -> Self {
        self.state(|post, _| post.published_at(laravel::now()))
    }

    pub fn scheduled(self) -> Self {
        self.state(|post, fake| post.published_at(fake.future(1.week())))
    }

    pub fn titled(self, title: impl Into<String>) -> Self {
        let title = title.into();
        self.state(move |post, _| post.title(&title))
    }
}
```

States run after `definition` in chain order, later ones overriding earlier values for the same
column, and the closure executes once per created row — capture a state parameter by value and pass
it to the setter by reference. For a one-off tweak, call `state` inline.

### Creating

`create()` inserts one model and returns it; chain `count(n)` before it to insert several and get a
`Vec`. Call custom state methods **before** `count`, because `count` transitions to `Many<User>`,
which supports `state`, `sequence`, and relationship helpers but not the factory's own methods.

```rust
let user = User::factory().create().await?;
let users = User::factory().unverified().count(3).create().await?;
let users = User::factory().count(50).create().quietly().await?;   // suppress events
```

Overrides go through `create!` (column names and types still compile-checked), through chained
setters after `create()`, combined with `has`, or as a list for distinct values:

```rust
let taylor = create!(User::factory() { name: "Taylor", email: "taylor@laravel.com" }).await?;
let abigail = User::factory().unverified().create().name("Abigail").await?;

let users = create!([User::factory() { name: "Taylor" }, User::factory() { name: "Abigail" }]).await?;
```

`sequence` varies an attribute per row, receiving the builder, `Faker`, and the zero-based index:

```rust
let users = User::factory()
    .count(10)
    .sequence(|user, _, index| user.email_verified_at((index % 2 == 0).then(laravel::now)))
    .create()
    .await?;
```

### Factory relationships

`has` creates children through a `#[has_one]` or `#[has_many]` relationship, setting each child's
foreign key and hydrating the relationship on the returned models, and nests for multi-level
trees. A `#[has_one]` takes a single factory without `count`; passing a factory for the wrong model
type fails to compile.

```rust
let user = User::factory().has(User::posts, Post::factory().published().count(3)).create().await?;

let users = User::factory()
    .count(5)
    .has(User::posts, Post::factory().count(3).has(Post::comments, Comment::factory().count(2)))
    .create()
    .await?;
```

`for_` associates created models with a shared parent through a `#[belongs_to]` (or `#[morph_to]`)
relationship, taking an existing model or a factory — one parent is created for the whole batch and
the definition's default factory is skipped. The first argument must be a relationship descriptor
(`Post::user`); passing a `create!` expression fails to compile, and passing the wrong direction of
a same-target pair panics with the fix.

On `#[belongs_to_many]`, `has` either creates and attaches new models or attaches existing ones
(a single model, array, `Vec`, or slice by value or reference). Extra join columns come from a
tuple with `db::values!` (or a closure receiving the zero-based index), or from `joined!` for a
typed join row:

```rust
let post = Post::factory().has(Post::tags, Tag::factory().count(3)).create().await?;
let posts = Post::factory().count(5).has(Post::tags, &tags).create().await?;
let post = Post::factory().has(Post::tags, (Tag::factory().count(2), db::values! { pinned: true })).create().await?;
let user = User::factory().has(User::roles, (Role::factory(), joined!(Membership { level: "owner" }))).create().await?;
```

Typed join rows are not re-queried after insert, so call `load(User::roles)` before reading their
fields. `has` also works across `#[morph_to_many]`/`#[morphed_by_many]` and populates the type
column; relationships declared with a join row do not hydrate the created models, so `load` first.

`recycle` reuses an existing model across every factory in the create tree — nested parents and
children, and factories passed to `for_` — wherever that type would otherwise be created. A slice
picks one model at random per parent, and `recycle` also works on a `create!` override:

```rust
let comments = Comment::factory().count(3).recycle(&user).create().await?;
let comment = create!(Comment::factory() { body: "Thanks!" }).recycle(&user).await?;
```

### After-creating callbacks

`after_creating` runs an async closure with each created model inside the factory's transaction; the
model arrives with factory-created relationships already loaded, and an error rolls the whole
transaction back:

```rust
pub fn admin(self) -> Self {
    self.after_creating(|user| async move {
        let role = Role::first_or_create(Role::name.eq("admin"), create!(Role { name: "admin" })).await?;

        user.roles().attach(&role).await?;

        Ok(())
    })
}
```

### Inserting many rows

`insert()` writes rows with batched multi-row `INSERT` statements and returns `()`. It sets
timestamps automatically but skips hooks, events, and `after_creating`, and it cannot create nested
parents — supply existing ones via `recycle`, `for_`, or explicit foreign keys, or the call errors
before executing.

```rust
Comment::factory().count(10_000).recycle(&users).recycle(&posts).insert().await?;
```

### Fake data

| Method | Returns |
|---|---|
| `name()`, `first_name()`, `last_name()`, `user_name()` | A person's name, or part of one |
| `email()` | An address at `example.com`, `example.org`, or `example.net` |
| `word()`, `words(5)`, `slug()`, `sentence()`, `paragraph()`, `paragraphs(3)` | Lorem ipsum and hyphenated slugs |
| `number(1..=100)`, `decimal(1..=999, 2)`, `float(0.0..=5.0)` | A number in the range |
| `boolean(25)` | `true` 25% of the time |
| `pick(&["draft", "review", "live"])` | One of the items |
| `past(30.days())`, `future(1.week())`, `between(start, end)` | A `Timestamp` |
| `past_date(30.days())`, `future_date(1.year())`, `date_between(start, end)` | A `Date` |
| `company()`, `street_address()`, `city()`, `state()`, `postal_code()`, `country()`, `country_code()`, `phone_number()` | Address book data |
| `url()`, `ipv4()`, `ipv6()` | Addresses reserved for examples |
| `uuid()`, `ulid()`, `alphanumeric(10)` | Identifiers |

`fake.unique().email()` keeps generated values distinct within the running application, appending a
number when one repeats (`ayla.hirthe.2@example.net`); `unique().number(..)` and
`unique().alphanumeric(..)` cannot append a suffix and panic near exhaustion. `unique()` tracks
only values generated in memory, not rows already in the table.

A plain-text string assigned to a `PasswordHash` column in a factory is hashed once per
application and cached, so 1,000 test users compute one hash; `create!` outside a factory always
hashes afresh.

Tests marked `#[laravel::test]` seed the faker from the test's name, so a failing fake value
reappears on the next run. Outside a test, call `Faker::seed(42)`.

### Testing with factories

Use factories to set up state, send requests, and verify with the database assertions
(`assert_model_exists`, `assert_model_missing`, and the rest). Because fake values vary per run,
assert against values your test set explicitly or read them from the returned models.

## Pagination

The paginator reads the current page from the request's `page` query parameter, fetches only that
page's rows, and builds the surrounding links. Always include an explicit `order_by` so rows stay
on consistent pages.

```rust
let subscribers = db::table("subscribers").order_by("email").paginate::<Subscriber>(15).await?;

let posts = Post::query().filter(Post::published.eq(true)).order_by(Post::created_at.desc()).paginate(15).await?;

let posts = Post::query().order_by(Post::id).simple_paginate(15).await?;    // SimplePaginator
let posts = Post::query().order_by(Post::created_at.desc()).cursor_paginate(15).await?;  // CursorPaginator
```

`paginate` runs a second count query for the total page count; `simple_paginate` skips it and
returns a `SimplePaginator`. Model queries are already typed, so no row type is needed, and
paginated model queries eager-load anything passed to `with`. `map` transforms each item before
returning the paginator.

Cursor pagination encodes the ordered column values of the last row into an opaque `cursor`
parameter, so it avoids both the `OFFSET` scan and rows shifting between pages; it fetches one
extra row to know whether another page exists. Order by columns that uniquely identify every row
(a timestamp then the primary key); ordered columns must be non-nullable, `db::table` queries must
select them, and model queries without `order_by` default to the primary key. Use `paginate` when
the UI needs numbered links.

| Method | Paginators | Description |
|---|---|---|
| `items()`, `into_items()` | All | `&[T]` or owned `Vec<T>` for the current page |
| `per_page()` | All | Items per page |
| `has_more_pages()` | All | Whether another page follows |
| `previous_page_url()`, `next_page_url()` | All | URL or `None` at either end |
| `map(f)` | All | Transform each item |
| `with_query_string()`, `appends(query)`, `with_path(path)` | All | Customize the generated URLs |
| `current_page()`, `url(page)` | `Paginator`, `SimplePaginator` | Current 1-based page, or the URL for one |
| `total()`, `last_page()`, `on_each_side(count)` | `Paginator` | Total rows, final page, links on each side |
| `previous_cursor()`, `next_cursor()`, `on_first_page()` | `CursorPaginator` | Cursor helpers |

URLs inherit the request path and append only `page`, so other query parameters are dropped.
`with_query_string()` preserves the whole string; `appends([("view", "grid")])` or a serializable
struct preserves chosen ones (omitting `None` fields); `with_path("/admin/users")` builds URLs from
another path. `appends` pairs naturally with `#[laravel::query]` filters, so an invalid bookmark
parameter is ignored instead of failing the page.

For several paginated lists on one page, give each a distinct query parameter with `page_name(..)`
(or `cursor_name` for cursor pagination) and call `with_query_string()` so paging one keeps the
others' position. When the page number comes from elsewhere (a JSON body, say), pass it with
`page(Option<u64>)` (or `cursor`); `None` falls back to the query string.

To paginate items from outside the builder, fetch one page yourself and construct
`Paginator::new(items, total, per_page, page)`, reading the page with
`pagination::current_page()`.

Paginators implement `Serialize`, encoding items under `data` beside the metadata:
`current_page`, `last_page`, `per_page`, `total`, `from`, `to`, `path`, `first_page_url`,
`last_page_url`, `prev_page_url`, `next_page_url`, and `links` (each `{url, label, page, active}`).
`links` includes the first two pages, three on each side of the current one, and the last two,
inserting `{"url": null, "label": "...", "active": false}` for gaps; `on_each_side(1)` narrows
that to one per side. `SimplePaginator` omits `last_page`, `last_page_url`, `links`, and `total`
(and includes `current_page_url` since 0.4.0); `CursorPaginator` serializes `data`, `path`,
`per_page`, `next_cursor`, `next_page_url`, `prev_cursor`, and `prev_page_url`. `map` keeps the
pagination metadata and links while replacing each item in `data` (e.g. with a summary struct).

In a view, loop the `links` array and mark each label `| safe` so the HTML entities in "Previous"
and "Next" render; extract that markup into a template macro when several views use it. With
Inertia, render `links` through `Link`, rendering labels as HTML (`dangerouslySetInnerHTML`).

For infinite scroll, pass the paginator through `inertia::scroll_with`, which takes a callback that
fetches the page, and let `<InfiniteScroll data="posts">` request only that prop — Inertia evaluates
prop closures only for requested props, so other queries are skipped:

```rust
inertia::render("Posts/Index", props! {
    posts => inertia::scroll_with(async || {
        Post::query().order_by(Post::id.desc()).cursor_paginate(15).await
    }),
    authors => inertia::lazy(async || User::query().order_by(User::name).get().await),
})
```

`inertia::scroll(posts)` wraps an already-fetched paginator, but eagerly evaluated props run before
Inertia inspects what was requested, so prefer `scroll_with` when the page has other props.

## Database configuration

### Connections

Settings live in `src/config/database.rs`. New applications define one `postgres` connection,
configured by `DB_CONNECTION` and `DATABASE_URL`:

```ini
DB_CONNECTION=postgres
DATABASE_URL=postgres://postgres@127.0.0.1/laravel
```

The driver comes from the URL scheme: `postgres://`, `mysql://`, `mariadb://`, or `sqlite:`.
MySQL and MariaDB share a wire protocol but differ in SQL, so use `mariadb://` for MariaDB servers
so the builder generates MariaDB-compatible SQL.

Each driver is a Cargo feature so only what you use compiles: `database-postgres`, `database-mysql`
(MySQL and MariaDB), `database-sqlite`. Without a driver feature the `laravel::db` module doesn't
exist, and the database session, cache, and queue drivers can't run.

SQLite keeps everything in one file:

```ini
DB_CONNECTION=sqlite
DATABASE_URL=sqlite://storage/app/database.sqlite?mode=rwc&journal_mode=wal&synchronous=normal
```

The path is relative to the application root, and `mode=rwc` creates the file on first use if the
parent directory exists. `journal_mode`, `synchronous`, and `busy_timeout` (milliseconds) may be set
in the URL; omitted options keep their defaults. Name a SQLite VFS with `vfs` — one SQLite includes
such as `unix-dotfile`, or one your application registers before it connects
(`?mode=rwc&vfs=unix-dotfile`).

Start extra connections from `Database::from_env(env)` so the default keeps reading
`DB_CONNECTION`, `DATABASE_URL`, `DB_MAX_CONNECTIONS`, `DB_TIME_PRECISION`, and the read/write
variables, then `add_connection(name, ConnectionConfig::new(url))`. Each connection pools up to 10
connections by default; raise the default's with `DB_MAX_CONNECTIONS` (keeping the combined total
across instances below the server's limit) and another connection's with
`.max_connections(20)`. Queries wait up to 30 seconds to acquire a connection; adjust with
`acquire_timeout`, `idle_timeout`, or `max_lifetime` (`.acquire_timeout(5.seconds())`). Pools open
lazily on the first query, so an unreachable database doesn't stop the application booting.

Short-lived passwords (0.4.0): give a `ConnectionConfig` a `.password_provider(|request| async move { .. })`
instead of putting an expiring password in `DATABASE_URL` (RDS/Aurora IAM tokens, rotating
secrets). It runs each time a physical connection opens, with the connection's host, port, and
username, inside `acquire_timeout`; each reader/writer host gets its own request. For MySQL IAM
add `enable_cleartext_plugin=true` to the URL alongside TLS. SQLite refuses a provider.

### Time precision

Connections store timestamps, date-times, and times with microsecond precision (6 fractional
digits) by default, and Laravel truncates a value to the connection's precision rather than letting
the database round it, so a row written at `laravel::now()` is never rounded into the future.
`DB_TIME_PRECISION` (0–6) changes it; chain `.time_precision(0)` on another `ConnectionConfig`. A
`.precision(n)` column should be at least the connection's precision — less makes the database round
incoming values, more still only receives values truncated to the connection's precision. Changing
`DB_TIME_PRECISION` after migrating needs a new migration with `.precision(n).change()`.

TLS, timeouts, and driver settings go in URL query parameters (`sslmode=require` on PostgreSQL,
`ssl-mode=REQUIRED` on MySQL, `journal_mode=wal` on SQLite). To run SQL each time the pool opens a
physical connection, call `.initialize("SET search_path TO app, public")` on the `ConnectionConfig`.
PostgreSQL keeps its default `plan_cache_mode` (`auto`); force custom plans per connection with
`initialize("SET plan_cache_mode = 'force_custom_plan'")` if a skewed column, partial index, or
`LIKE` prefix degrades. Through a transaction-mode pooler such as PgBouncer, add
`statement_cache_capacity=0` to the URL or call `.statement_cache_capacity(0)` on `PostgresOptions`.
PostgreSQL connections cache prepared statements by SQL text and parameter types, retry once
outside a transaction when DDL invalidates a plan (`0A000`/`26000`), and bind native `ENUM`
columns from Rust strings/`#[derive(Enum)]` without casts. Because string, `Ulid`, JSON, and
`Vector` bindings let PostgreSQL infer their type, raw SQL that gives no hint (e.g.
`concat('%', $1, '%')` or `($1 IS NULL OR status = $2)`) needs an explicit cast like `$1::text`.

Lost connections (0.5.0): before reusing a connection Laravel pings it if it has been idle for
more than one second (no pings while the pool is idle). If the connection drops while a query
runs, Laravel reconnects and runs the query once more — reads and writes, except cursors and
queries inside a transaction. A write the database committed before the drop can be applied
twice; give writes that must not repeat a unique reference and enforce it with a unique index.
`retry_on_lost_connection()` no longer exists — delete calls to it.

### Raw queries

`db::query!` writes SQL with Rust variables in braces; each is bound as a parameter, so a variable
can never inject SQL. The macro does not check SQL against the schema at compile time.

```rust
let user = db::query!("SELECT id, name FROM users WHERE id = {id}").select_one().await?.or_abort(404)?;
let name: String = user.try_get("name")?;

let users = db::query!("SELECT id, name FROM users WHERE active = {active}").select().await?;
let count = db::query!("SELECT COUNT(*) FROM users").scalar::<i64>().await?.unwrap_or(0);
```

`select` returns every row, `select_one` the first, and `try_get` reads a column by name or
zero-based position. `select_result_sets` collects each result set of a multi-set call (a stored
procedure) in order, readable via `.rows`.

Writes use `insert()`, `update()`, and `delete()` (`update`/`delete` return the affected count), and
`statement()` runs anything that returns nothing (`DROP TABLE`). `unprepared()` sends SQL verbatim
for several semicolon-separated statements, cannot bind, and errors if the query captures variables.

Captures name a variable or a field (`{email}`, `{user.id}`, `{form.address.city}`) and borrow it;
compute anything else into a variable first. `{...name}` spreads a `Vec`, array, or slice into one
parameter per item, and an empty list errors without running — check first. Place captures outside
SQL quotes and comments, and write a literal brace as `{{` or `}}`. On PostgreSQL, string, `Ulid`,
JSON, and `Vector` bindings leave their SQL type to be inferred so native enums, `citext`, and
`char(n)` indexes work; cast the placeholder in SQL when nothing else gives PostgreSQL the type
(`concat('%', {search}::text, '%')`).

`{...users(name, email)}` expands a collection into one parenthesized row per item after `VALUES`,
binding the listed fields; each field is a parameter and the same parameter limits apply.

To map rows into structs, derive `db::FromRow` and call `select_as`/`select_one_as`. Fields map by
name, `#[db(rename = "..")]` maps another column, extra columns are ignored, and a missing column or
a `NULL` in a non-`Option` field errors. `#[db(json)]` decodes a JSON column into any `Deserialize`
field (on an `Option` field, both SQL NULL and JSON `null` read as `None`). `Newtype` makes a
single-field wrapper bind and decode as its inner value. For custom conversions implement
`db::Decode`, using `index` (the zero-based column position) with `row.try_get`, or `row.raw` for a
column type of its own (see Custom database types under Schema).

### Returning IDs and rows

`insert_returning_id()` returns the new ID (`RETURNING id` on PostgreSQL and SQLite; on MySQL and
MariaDB omit the clause and Laravel reads the auto-increment value). For whole rows, write
`RETURNING` and use `insert_returning_as`, `update_returning_as`, `delete_returning_as` (first row
as `Option<T>`) or the `_all_as` forms (`Vec<T>`); the variants without `_as` return `Row`s for
`try_get`. PostgreSQL and SQLite support `RETURNING` on all three statements, MariaDB on `INSERT`
and `DELETE`, and MySQL not at all.

### Values, errors, and streaming

`db::Json` types bind as a standard parameter; a `Vec` captured as `{roles}` binds as one JSON
value while `{...roles}` spreads it. Deriving `Enum` stores a fieldless enum as text using its
Serde names (a string matching no variant errors when read); enums whose variants hold data derive
`db::Json` and live in a JSON column. `Uuid` binds natively on PostgreSQL and as text elsewhere,
and `Ulid` always as text. Use `std::net::IpAddr` (or `Ipv4Addr`/`Ipv6Addr`) to read and write
`ip_address` columns, whether the database stores them as PostgreSQL's native `inet` or as text
(a `String` field can't read an `inet` column since 0.6.0). `Decimal` maps to `NUMERIC` on
PostgreSQL, `DECIMAL` on MySQL, and `NUMERIC` or text on SQLite — parse from strings, not floats,
and store higher-precision decimals in a text column on SQLite since it stores fractional
`NUMERIC` as floating point.

Failures return `laravel::Error`, so `?` from a handler yields a `500`. The message includes the
database error, connection name, driver, and SQL (bound values are omitted) plus the call site.
Classify with `db::is_unique_violation`, `db::is_foreign_key_violation`, `db::is_check_violation`,
and `db::is_lost_connection`.

`select` loads every row into memory; `each(async |row| { .. })` processes one at a time and stops
on the first error (it holds a pooled connection, and its closure can't mutate outside variables).
`cursor()` returns a stream for collecting, totalling, or stopping early, and `cursor_as::<T>()`
maps rows into a `db::FromRow` struct.

### Transactions

`db::transaction` commits when the closure returns `Ok` and rolls back on error, and returns the
closure's value after the commit. Run one on another connection with
`db::connection("reporting")?.transaction(..)`. Every query on that connection joins the
transaction even without `tx`, so helpers and model queries see uncommitted rows and roll back
together — the session, cache, and queue stores, the `unique`/`exists` validation rules, and
awaited listeners all participate.

Calling `db::transaction` inside another creates a savepoint: the inner failure rolls back only its
own writes. `db::in_transaction()` (0.4.0) reports whether the default connection has an open
transaction (or call `in_transaction()` on a connection). Since 0.4.0 writable SQLite connections
use `BEGIN IMMEDIATE`, taking the write lock when the transaction begins. A few queries behave
differently inside a transaction:

- A query from a `task::spawn` task fails, because the task could outlive the transaction.
- To keep an audit entry even if the transaction rolls back, write it with
  `db::default_connection()?.outside_transaction()`; on SQLite write it before or after the
  transaction instead, because the transaction already holds the write lock.
- On MySQL and SQLite a query inside an `each` closure fails, because the cursor holds the
  transaction's connection — read with `select` first.
- MySQL commits when it runs a statement that changes a table, so keep schema changes out.

Observing a transaction (0.4.0): call `db::observe_transaction()` inside a transaction (or
`transaction.observe()` on a manual transaction) to get a `TransactionObserver` whose
`wait().await` resolves to `TransactionOutcome::{Committed, RolledBack, Unknown}` after the
transaction ends (e.g. in a `task::background` task for metrics or an audit log). `outcome()`
polls without waiting. Don't await it inside the transaction it observes; `observe_transaction()`
returns `None` outside a transaction.

`transaction_with_attempts(3, async |tx| { .. })` retries a closure on a deadlock or MySQL/SQLite
lock wait timeout, up to the given total attempts. Each attempt runs a fresh copy, so the closure
must be `Clone` and may borrow but not change your variables; other errors don't retry. Keep
side effects that can't run twice out of the closure and register them as after-commit work.

`db::after_commit(async move || { .. })` registers work from anywhere inside a transaction; it runs
immediately when no transaction is active, is discarded on rollback, and waits for the outermost
commit inside a savepoint. The callback runs after the connection is released, so it may query the
committed data, and its closure must own what it captures. A failing callback makes
`db::transaction` return an `AfterCommitError` while the data stays committed. Callbacks live in
memory, so for durable follow-up dispatch a queued job — jobs and events dispatched in a transaction
wait for the commit, except listeners marked `at_dispatch`.

To commit or roll back yourself, use `db::begin()` (or `begin` on a connection); `begin` on a
transaction creates a savepoint. `commit()` and `rollback()` end it, and dropping an uncommitted
transaction rolls it back:

```rust
let mut transaction = db::begin().await?;
db::query!(transaction, "INSERT INTO notes (body) VALUES ('Keep this note')").insert().await?;

let mut savepoint = transaction.begin().await?;
db::query!(savepoint, "INSERT INTO notes (body) VALUES ('Discard this note')").insert().await?;
savepoint.rollback().await?;

transaction.commit().await?;
```

Queries that don't go through the transaction, and `db::after_commit`, join it only inside
`transaction.scope(async |tx| { .. })`.

### Multiple connections

`db::query!` runs on the default connection; pass another before the SQL
(`db::query!(reporting, "..")`). `db::default_connection()` returns the default; handles are cheap
to clone and open no pool until the first query. Raw SQL is not translated across engines, so match
on `connection.driver()` (`Driver::Postgres`, `MySql`, `MariaDb`, `Sqlite`) for engine-specific
SQL.

`db::using_connection("tenant_42", async { .. })` makes a connection the default for the duration
of a future, covering the query builder and models; tasks started with `task::spawn` inherit the
override but raw Tokio tasks don't.

Register and remove named connections at runtime by injecting `DatabaseManager`. `add_connection`
registers lazily and `remove_connection` unregisters and closes the pool once active queries
finish:

```rust
use laravel::config::database::ConnectionConfig;
use laravel::container::Inject;
use laravel::db::DatabaseManager;

pub async fn connect_shard(database: Inject<DatabaseManager>, shard: &str, url: String) {
    database.add_connection(shard, ConnectionConfig::new(url));
}

pub async fn disconnect_shard(database: Inject<DatabaseManager>, shard: &str) {
    database.remove_connection(shard);
}
```

Registered connections stay until removed, so keep their number bounded. For a one-off connection,
`database.connect(ConnectionConfig::new(url))?` creates an unregistered one whose pool closes when
the handle drops.

### Read and write replicas

List replica hosts in `DB_READ_HOSTS`, comma-separated; each takes `DATABASE_URL`'s credentials,
database, and options and changes only the host (and port when given), and Laravel picks one at
random per new connection:

```ini
DATABASE_URL=postgres://app:***@primary.internal/app
DB_READ_HOSTS=replica-1.internal,postgres://reader:***@replica-2.internal/app
DB_WRITE_URL=postgres://app:***@writer.db.internal/app
```

A replica needing its own credentials or database name is listed as a full URL and used as written;
both forms may be mixed. `DB_WRITE_URL` gives the primary its own URL, and writes and transactions
then use it while host-only replicas still inherit from `DATABASE_URL`. Every URL on a connection
must use the same driver. Tests that refresh the database still create it from `DATABASE_URL`.

Other connections get replicas in `src/config/database.rs` with `.read(Endpoint::hosts([..]))`
(which keeps the connection's credentials and changes only the host) or `.read(Endpoint::new(url))`
for other credentials; `env.get::<Endpoint>("REPORTING_READ_HOSTS")` reads a list in
`DB_READ_HOSTS` format.

Routing follows the method: `select`, `select_one`, `scalar`, and cursors read from a replica;
writes, returning methods, and every query in a transaction use the writer. Once a request, job, or
command writes, later reads use the writer for the rest of it, so it always reads its own writes —
set `DB_STICKY=false` or call `.sticky(false)` to keep them on replicas. Force one query onto the
writer with `use_write_connection()`, or every read for the rest of the request with
`use_write_connection_when_reading(true)`.

To stop the *next* requests seeing a stale replica, append `PreventStaleDatabaseReads` to the `web`
middleware group — for two seconds after a write to the default connection, reads on that
connection go to the writer for requests in the same session. Pass a duration for more:
`PreventStaleDatabaseReads::new(5.seconds())`. It must run after `StartSession`, and the database
session driver loads the session from the writer regardless.

### Listening for queries

Register `db::listen` in a `booted` callback in `src/app.rs` (or a service provider's `boot`):

```rust
.booted(async |_| {
    db::listen(|query| {
        if query.elapsed > 500.milliseconds() {
            let types: Vec<_> = query.bindings.iter().map(|binding| binding.type_name).collect();

            tracing::warn!(connection = %query.connection, sql = %query.sql, bindings = ?types,
                elapsed = %query.elapsed, location = %query.location, "Slow query");
        }
    });
})
```

The listener receives a `QueryInfo` for every successful query on every connection, including
transaction begins, commits, rollbacks, and savepoints, exposing `connection`, `sql`, `elapsed`,
`location`, and `bindings`. Each binding gives its Rust `type_name` while leaving `value` as `None`
by default, so passwords and tokens stay out of logs.

### Testing the database

Tests that touch the database need tables and a clean slate. New applications call
`refresh_database` in `src/testing.rs` so each test starts from your migrations and rolls back when
it ends. For assertions, seeding, and refreshing, see the testing guide.

Guides: <https://laravel.com/rust/docs/database> ·
<https://laravel.com/rust/docs/queries> ·
<https://laravel.com/rust/docs/models> ·
<https://laravel.com/rust/docs/model-relationships> ·
<https://laravel.com/rust/docs/schema> ·
<https://laravel.com/rust/docs/migrations> ·
<https://laravel.com/rust/docs/seeding> ·
<https://laravel.com/rust/docs/factories> ·
<https://laravel.com/rust/docs/pagination>
