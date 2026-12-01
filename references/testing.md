> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Testing & Streams

Modules: `laravel::testing`, `laravel::stream`, attribute macro `#[laravel::test]`.

## Patterns ✅ / Anti-Patterns ❌

- ✅ Write application tests with `#[laravel::test]`; a test taking an `Application` gets a fresh, booted app. ❌ Start a server or bind a socket — `MakesHttpRequests` sends requests through middleware, routing, and error handling without a socket.
- ✅ Import `laravel::testing::prelude::*` to get the test traits. ❌ Call `app.get(...)` without the traits in scope — they are trait methods.
- ✅ One `Application` argument per test. ❌ Two `Application` arguments — the docs mark that example "This example deliberately fails to compile".
- ✅ `#[laravel::test(app = path::to::factory)]` to boot from another factory. ❌ Assume a no-argument test has an application — it "runs without an application".
- ✅ Use `travel`/`swap`/`listener` on `Application` to move the clock, fake a service, or run one listener. ❌ Patch globals or sleep for time-dependent behavior.
- ✅ Import `StreamExt` where you call its methods (`map`, `filter`, `then`, `chain`). ❌ Call stream methods without the import — "you can call them only where `StreamExt` is imported".
- ✅ Depend on `laravel::stream` re-exports. ❌ Add a direct `futures-util` dependency — Laravel re-exports the traits so applications don't need that crate.
- ✅ `try_stream!` + `try_collect` for streams of `Result`. ❌ `unwrap` per item; the stream sends the error as its last item.

## API surface

`laravel::testing` — structs: `TestCommand`, `TestCommandResult`, `DatabaseAssertion`, `AssertableJson`, `TestCallback`, `TestJob`, `TestJobResult`, `TestRequest`, `TestResponse`, `TestRun`, `TestWorkflow`. Traits on `Application` via `prelude`:

- `MakesHttpRequests` — sends requests in tests without opening a socket; returns `TestResponse` with assertions (`assert_ok`, `assert_see`, `assert_json_matches`, `assert_redirect_to_route` in docs).
- `MakesConsoleRequests` — runs console commands, captures output (`TestCommand`, `TestCommandResult`).
- `RunsJobs` — runs one attempt of a queued job, or one method of a batch callback, in the test's process.
- `RunsWorkflows` — runs a workflow until it finishes or suspends; the test can resume it.
- `InteractsWithDatabase` — asserts what a test left in the database.

`Application` test methods: `travel` (and other time-travel methods), `swap` (replace a service with a fake), `listener` (run one event listener).

https://docs.rs/laravel-rust/0.1.1/laravel/testing/index.html

`#[laravel::test]` — runs a sync or async unit test, or an application test. Application comes from `app::testing::create` by default; override with `#[laravel::test(app = path::to::factory)]`. A test naming a factory runs in its scope even without the argument. Async tests run on a current-thread Tokio runtime. Return values, `#[should_panic]`, `#[ignore]` work as in ordinary Rust tests.

https://docs.rs/laravel-rust/0.1.1/laravel/attr.test.html

`laravel::stream` — `Stream` (async `Iterator`), `StreamExt` (`map`, `filter`, `then`, `chain`), `TryStreamExt` (`try_collect`, `try_next`), macros `stream!`/`try_stream!` (from the `async-stream` crate), `BoxStream` (type returned by row-streaming methods such as a query's `cursor` and `chunk_by_id`). Traits come from `futures-util`, re-exported.

https://docs.rs/laravel-rust/0.1.1/laravel/stream/index.html

## Worked example

Application test through the prelude (`no_run` example, verbatim):

```rust
use laravel::testing::prelude::*;

# mod users { pub async fn show() {} }
# async fn test(app: Application) {
app.get("/").await.assert_ok().assert_see("Welcome");

app.post("/users")
    .json(serde_json::json!({ "name": "Taylor" }))
    .await
    .assert_redirect_to_route(users::show, 1);
# }
```

https://docs.rs/laravel-rust/0.1.1/laravel/testing/index.html

`#[laravel::test]` unit and async tests, then a factory-scoped application test (verbatim):

```rust
#[laravel::test]
fn arithmetic() {
    assert_eq!(2 + 2, 4);
}

#[laravel::test]
async fn asynchronous_work() -> laravel::Result<()> {
    Ok(())
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/attr.test.html

```rust
use laravel::Application;
use laravel::testing::MakesHttpRequests;

#[laravel::test(app = create)]
async fn health_check(app: Application) {
    app.get("/up").await.assert_ok();
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/attr.test.html

Stream combinators, `stream!`, `try_stream!`, and a typed `BoxStream` boundary (verbatim; the first three are compile-checked blocks, the last is `no_run`):

```rust
use laravel::stream::{self, StreamExt};

# #[tokio::main(flavor = "current_thread")]
# async fn main() {
let doubled: Vec<u32> = stream::iter([1, 2, 3]).map(|n| n * 2).collect().await;

assert_eq!(doubled, [2, 4, 6]);
# }
```

https://docs.rs/laravel-rust/0.1.1/laravel/stream/index.html

```rust
use laravel::stream::{StreamExt, stream};

# #[tokio::main(flavor = "current_thread")]
# async fn main() {
let countdown = stream! {
    for n in (1..=3).rev() {
        yield n;
    }
};

assert_eq!(countdown.collect::<Vec<_>>().await, [3, 2, 1]);
# }
```

https://docs.rs/laravel-rust/0.1.1/laravel/stream/index.html

```rust
use std::num::ParseIntError;

use laravel::stream::{TryStreamExt, try_stream};

# #[tokio::main(flavor = "current_thread")]
# async fn main() {
let numbers = try_stream! {
    for line in ["1", "2", "three"] {
        yield line.parse::<u32>()?;
    }
};
let numbers: Result<Vec<u32>, ParseIntError> = numbers.try_collect().await;

assert!(numbers.is_err());
# }
```

https://docs.rs/laravel-rust/0.1.1/laravel/stream/index.html

```rust
use laravel::model::model;
use laravel::stream::{BoxStream, TryStreamExt};

#[model]
pub struct Post {
    pub id: i64,
    pub title: String,
}

async fn titles(mut pages: BoxStream<'static, laravel::Result<Vec<Post>>>) -> laravel::Result<Vec<String>> {
    let mut titles = Vec::new();
    while let Some(page) = pages.try_next().await? {
        titles.extend(page.into_iter().map(|post| post.title));
    }

    Ok(titles)
}

# async fn example() -> laravel::Result<()> {
let titles = titles(Post::query().chunk_by_id(100)).await?;
# Ok(()) }
```

https://docs.rs/laravel-rust/0.1.1/laravel/stream/index.html

## Configuration

- No feature flags or env vars are documented on the fetched `testing`, `stream`, or `attr.test` pages. Testing tools are part of the crate's main docs with no feature gate shown.
- Test runtime config is via the attribute: `#[laravel::test]` (no app) vs `#[laravel::test] async fn f(app: Application)` (fresh app from `app::testing::create`) vs `#[laravel::test(app = path::to::factory)]`. Async tests run on a current-thread Tokio runtime — `[documented on the attr.test page]`.
- Database refresh, fakes, and test configuration are covered by the testing guide linked from the module docs (`docs/testing.md`); the fetched API page documents no env vars for them.
