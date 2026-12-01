> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Models & database

Modules: `model`, `db`, `pagination`, `numeric`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ `features = ["database"]` — enabling `database` without a driver feature is a compile error.
- ✅ `features = ["database-sqlite"]` (or `-postgres` / `-mysql`) — one driver feature enables `laravel::db` and `laravel::model`.
- ❌ String-building SQL with user values — `query!` rejects `?`/`$1` placeholders and bindings inside quotes/comments.
- ✅ `db::query!("SELECT * FROM users WHERE email = {email}")` — captured values bind as parameters.
- ❌ `f64` for money — binary floats round.
- ✅ `numeric::Decimal` created by parsing text (`"19.99".parse()?`); serializes as a string.
- ❌ Treating a relation field as a column — rows leave it unloaded and `update` never writes it.
- ✅ `User::query().with(User::posts)` to eager-load; the macro also adds `user.posts()` to start the query.
- ❌ Deriving `Clone`/`Debug`/`Serialize` on a `#[model]` struct — the macro already derives them.
- ✅ Mark secret columns `#[serde(skip)]`; every column serializes by default.
- ❌ Naming a field `query`, `find`, `fill`, `update`, … — collides with macro-generated methods.
- ✅ Rename the field and keep the column name with `#[column("..")]`.

## API surface

`#[model]` (attribute macro) options and field attributes:

| Option / attribute | Meaning |
| --- | --- |
| `table = ".."` | Table; defaults to pluralized snake case (`BlogPost` → `blog_posts`) |
| `connection = ".."` | Connection queries run on, instead of the default |
| `route_key = ".."` / `hooks` | Field for route model binding, instead of the key / you implement `Hooks` yourself, otherwise defaults are generated |
| `#[key]` / `#[column("..")]` | The key field, instead of `id` / the field's explicit column name |
| `#[default]` | Database supplies the value on insert when left out |
| `#[belongs_to]` / `#[has_one]` / `#[has_many]` / `#[belongs_to_many]` | Relations, with `foreign_key`/`local_key`/`owner_key`; `#[has_one]` takes `latest_of_many`, `oldest_of_many`, or `of_many`; `#[has_one_through(A::first, B::second)]`, `#[has_many_through(..)]` reach rows through named relations |
| `filter = ..` on relation attributes | Condition every related row meets, e.g. `filter = !Post::published_at.is_null()` |

Generated: `Clone`, `Debug`, `Serialize`; `Model`, `FromRow`, `RouteModel`, `Hooks`; one `Column`
constant per field (`Person::slug`); methods `query`, `all`, `find`, `find_or_fail`, `find_many`,
`first_where`, `create`, `destroy`, `first_or_create`, `update_or_create`, `upsert`, `update`,
`increment`, `decrement`, `delete`, `delete_quietly`, `fresh`, `refresh`, `is`, `is_not`,
`without_relations`, `replicate`, `load`. `create`/`update` return builders (`PersonCreate`,
`PersonUpdate`); `create!`/`update!` build them from struct syntax. Each write dispatches
`Created`/`Updated`/`Deleted` after the write. `created_at`/`updated_at` fields of type
`Timestamp` or `Option<Timestamp>` are set automatically (updates truncate to the connection's
`time_precision`); query `insert` sets neither.

`laravel::db`:

- `db::query!` — returns `AnyQuery` or `Query`; `{value}` binds, `{...values}` expands a collection,
  `{...users(name, email)}` one parenthesized row per item; run with `.select()`, `.select_one()`,
  `.insert()`, `.update()`. First argument may be a connection or transaction; a query on a
  connection with a transaction open in this task joins it (`connection.outside_transaction()` opts out).
- `db::table("users")` — a [`Builder`] with no model; `db::transaction(async |tx| ..)` runs writes in one transaction.
- `default_connection()` / `connection()` → `AnyConnection`; `connection_for()` → native `Connection`;
  `default_connection_for::<Sqlite>()`.

```rust
pub struct Builder<M = ()> { /* private fields */ }
```
https://docs.rs/laravel-rust/0.1.1/laravel/db/struct.Builder.html

Run methods: `get<T>() -> impl Future<Output = Result<Vec<T>, Error>> where T: FromRow`, `first<T>()`,
`find<T>(id: impl IntoExpr)`, `sole<T>()` (404 `RecordNotFound` / 500 `MultipleRecordsFound`), `value<T>(column)`, `pluck<T>(column)`,
`exists()`, `count() -> u64`, `min/max/sum<T>(column)`, `avg(column) -> Option<f64>`, `cursor<T>()` (stream); integer `sum` decodes into `i64` or `Decimal`.

`laravel::pagination`: a query's `paginate`, `simple_paginate`, or `cursor_paginate` returns
`Paginator`, `SimplePaginator`, or `CursorPaginator`; serializes items under `data` beside
`current_page`, `last_page`, `per_page`, `total`, `from`, `to`, `path`, `first_page_url`,
`last_page_url`, `prev_page_url`, `next_page_url`, `links`.

```rust
pub struct Paginator<T> { /* private fields */ }
```
https://docs.rs/laravel-rust/0.1.1/laravel/pagination/struct.Paginator.html

Also: `new(items, total, per_page, current_page)`, `items`, `into_items`, `map`, `current_page`, `last_page`, `per_page`, `total`,
`has_more_pages`, `url(page)`, `page_name`, `previous_page_url`, `next_page_url`, `with_query_string`,
`appends(query)` (panics on non-pair/non-single-value fields), `with_path(path)`, `on_each_side(count)` (default 3).

`laravel::numeric` — available with or without the `database` feature:

```rust
pub struct Decimal(/* private fields */);
```
https://docs.rs/laravel-rust/0.1.1/laravel/numeric/struct.Decimal.html

Methods: `round(&self, round_digits: i64) -> Decimal` (half-even), `with_scale`, `abs`,
`normalized`, `is_zero`, `is_integer`, `fractional_digit_count`, `to_i64`, `to_f64`. Implements
`Decode` (`NULLABLE = false`), arithmetic ops, `Serialize` (as string), `Deserialize` (string or
JSON number).

## Worked example

```no_run
# async fn example() -> laravel::Result<()> {
use laravel::model::model;
use laravel::time::Timestamp;

#[model]
pub struct User {
    pub id: i64,
    pub name: String,
    pub email: String,
    pub votes: i64,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

let popular: Vec<User> = User::query()
    .filter(User::votes.gt(100) & User::email.ends_with("@laravel.com"))
    .order_by(User::name)
    .get()
    .await?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/model/index.html

```no_run
# async fn example() -> laravel::Result<()> {
use laravel::db;

let active = true;
let users = db::query!("SELECT id, name FROM users WHERE active = {active}")
    .select()
    .await?;

for user in users {
    let name: String = user.try_get("name")?;
}

db::transaction(async |tx| {
    db::query!(tx, "UPDATE accounts SET balance = balance - 25 WHERE id = 1").update().await?;
    db::query!(tx, "UPDATE accounts SET balance = balance + 25 WHERE id = 2").update().await?;

    Ok(())
})
.await?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/db/index.html

## Configuration

- Features: `database-sqlite`, `database-postgres`, `database-mysql` (drivers for `laravel::db`
  and models in `laravel::model`); `search` needs one of these too. Model option
  `connection = ".."` selects a named connection instead of the default.
- `Timestamp` values come from `laravel::now`; updates truncate to the connection's
  `time_precision` (`laravel::config::database::ConnectionConfig::time_precision`). MariaDB
  needs version 10.5 or later for creates.
- Paginators read the `page` query parameter (`cursor` for cursor pagination) from the current request.
- `Decimal` request decoding keeps exact numeric text for ordinary fields; through Serde `untagged`
  or `flatten` (buffered), send decimals as strings.
