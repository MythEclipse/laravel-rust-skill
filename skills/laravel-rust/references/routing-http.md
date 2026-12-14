> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Routing, handlers, middleware, and HTTP

Official guides: `routing`, `handlers`, `middleware`, `requests`, `responses`, `urls`,
`errors`, `rate-limiting`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Linking by URI string (`"/posts/42"`). ✅ Link by handler: `route!(posts::show, &post)?` — the compiler catches renames.
- ❌ Axum's `Form<T>`, `Json<T>`, or `Query<T>` for request input. ✅ Laravel's `Valid<T>`, `Query<T>` (`#[laravel::query]`), or `Request::parse`. Axum's extractors return plain text and skip your error handling, so users never see their validation errors.
- ❌ Putting `Request` or `Valid<T>` before another argument. ✅ They read the body, so they must be **last**. Add `#[debug_handler]` to find the offender.
- ❌ Assuming `GET` needs a separate `HEAD` route. ✅ A `GET` route already answers `HEAD`.
- ❌ Forgetting `without_middleware::<PreventRequestForgery>()` on webhooks. ✅ Stripe can't send a CSRF token; exclude the route.
- ❌ Reading the body in middleware without loading it first. ✅ Laravel doesn't read a body until asked — see "Input in middleware".
- ❌ Expecting `419 Page Expired` on CSRF failure. ✅ Since 0.3.0 it is `403` with `laravel::http::middleware::TokenMismatch` and an `X-CSRF-Error: token-mismatch` header.

## Routing

```rust
use laravel::prelude::*;

pub fn routes(route: &mut Router) {
    route.get("/greeting", async || "Hello World");
    route.get("/users/{user}", users::show);
    route.post("/users", users::store);
}
```

A route file is a function taking `&mut Router`. Register it in `src/app.rs`:

```rust
Application::configure()
    .with_routing(|routing, _| {
        routing
            .web(routes::web::routes)   // web group: sessions, encrypted cookies, CSRF
            .api(routes::api::routes);  // api group: stateless, prefixed /api
    })
```

`routing.routes(..)` registers a file in neither group — no session, no CSRF, no prefix.
`api_prefix("/api/v1")` changes the API prefix. The closure's second argument is the
configuration, so `if config.app.debug { .. }` registers routes only in some environments.

| Method | Notes |
|---|---|
| `route.get/post/put/patch/delete/options(uri, handler)` | One verb each |
| `route.on(&[Method::GET, Method::POST], uri, handler)` | Several verbs |
| `route.any(uri, handler)` | Every verb |
| `route.redirect(from, to)` / `route.permanent_redirect(from, to)` | `302` / `301`, no handler |
| `route.view(uri, "name")` / `route.inertia(uri, "Page")` | Render without a handler |
| `route.fallback(handler)` | Catches unmatched `GET`/`HEAD` |
| `route.prefix(..).middleware(..).group(\|route\| { .. })` | Group attributes |
| `route.fallback` in `web` vs `api` | Each handles only URIs under its own prefix |

`route:list` prints every route; `-v` adds middleware, `--json` prints JSON,
`--path=admin` / `--handler=users` filter.

### Parameters

```rust
route.get("/users/{user}", users::show);                 // Params<u64>
route.get("/posts/{post}/comments/{comment}", c::show);  // Params<(u64, u64)>
route.get("/files/{*path}", files::show);                // wildcard, keeps slashes
route.get("/archive/{year?}/{month?}", archive::show);   // optional, must be last
```

A parameter that doesn't parse into its type is a `404` — the type **is** the constraint.
Precedence when several routes match: fixed segment beats `{param}` beats `{*wildcard}`.

Optional parameters can arrive as a named struct, which avoids mixing up `year`/`month`:

```rust
#[derive(Deserialize)]
pub struct ArchiveParams {
    year: Option<u16>,
    month: Option<u8>,
}

pub async fn show(Params(params): Params<ArchiveParams>) -> String { .. }
```

Restrict to a fixed set by using an enum:

```rust
#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Category { Movies, Songs, Paintings }
```

### Models in route parameters

Taking the model as an argument binds it automatically — a missing row is a `404` before
the handler runs:

```rust
pub async fn show(post: Post) -> String { post.title }
```

`/blog/{post:slug}` binds by another column. Outside a handler's arguments (e.g. in
middleware) use `request.model("post").await?`. If the parent parameter name matches
neither the parent model nor a `#[belongs_to]` relationship, the child binds **without
scoping** — so name parameters after the relationship.

### Resource routes

```rust
use laravel::routing::{Action, resource};

resource!(photos);                                    // 7 CRUD routes
resource!(invoices::{index, show});                   // only these
resource!(photos).except([Action::Create, Action::Edit]);
resource!(photos::comments);                          // nested: /photos/{photo}/comments
resource!(photos::comments).shallow();                // single-comment URIs drop the photo
resource!(profile).single();                          // no ID in URIs; no index
```

Actions map to handlers named `index`, `create`, `store`, `show`, `edit`, `update`,
`destroy`. The resource name is the module name with underscores as dashes; the parameter is
its singular. A module without `create`/`edit` (an API module) gets only the other routes.

### Linking

```rust
let url = route!(users::show, 1)?;         // http://localhost/users/1
let url = route!(posts::show, &post)?;     // fills from the model's route key
redirect!(comments::show, &post, &comment); // positional, URI order
```

## Handlers

A handler is an async fn in `src/http/handlers/<module>.rs`, declared in
`src/http/handlers/mod.rs`.

```rust
use laravel::inertia::{self, Page, props};
use laravel::model::create;
use laravel::prelude::*;

use crate::models::Post;

#[laravel::input(fills = Post)]
#[validate(authenticated)]
pub struct NewPost {
    #[validate(required, max_length(255))]
    pub title: String,
    #[validate(required)]
    pub body: String,
}

pub async fn index() -> laravel::Result<Page> {
    let posts = Post::all().await?;
    Ok(inertia::render("Posts/Index", props! { posts }))
}

pub async fn show(post: Post) -> Page {
    inertia::render("Posts/Show", props! { post })
}

pub async fn store(Valid(input): Valid<NewPost>) -> laravel::Result<Redirect> {
    let post = create!(Post { ..input }).await?;
    Ok(redirect!(show, &post))
}
```

| Argument | What it is |
|---|---|
| A model (`Post`) | The model the route parameter named after it finds |
| `Authenticated<User>` | The logged-in user; redirects guests to the login page |
| `Auth<User>` | Auth state, for pages guests also see |
| `Valid<T>` | Validated input — **must be last** |
| `ValidRequest<T>` | Validated input **and** the request via `into_parts()` |
| `Query<T>` | Query string parsed into a `#[laravel::query]` struct |
| `Request` | The request — **must be last** |
| `Session` | The session, on `web` routes |
| `Params<T>` | Route parameters |
| `Inject<T>` | A container service |
| `Section<T>` | One of your config sections |
| `Inertia` | Inertia state for page options |

`#[debug_handler]` turns "this function can't handle requests" into a precise error.

## Middleware

```rust
use laravel::http::{Next, Request, Response, middleware};

#[middleware]
pub async fn ensure_token_is_valid(request: Request, next: Next) -> laravel::Result<Response> {
    if request.header("x-api-token") != Some("my-secret-token") {
        laravel::abort!(403);
    }

    Ok(next.run(request).await)
}
```

Code before `next.run` runs before the handler; code after runs once the response exists.
Middleware may take the same arguments as handlers, placed **before** `request`.

Registration:

```rust
// Global, in src/app.rs
.with_middleware(|middleware, _| {
    middleware.append(add_server_timing);   // or prepend(..)
})

// Per route or group
route.get("/profile", profile::show).middleware(Authenticate);
route.middleware((Authenticate, RequireVerifiedEmail)).group(|route| { .. });

// Into the framework's own groups
.with_middleware(|middleware, _| {
    middleware.web(|web| { web.append(add_server_timing); });
    middleware.api(|api| { api.prepend(ensure_token_is_valid); });
})
```

Exclude a group middleware from one route:

```rust
use laravel::http::middleware::PreventRequestForgery;

route
    .post("/webhooks/stripe", webhooks::stripe)
    .without_middleware::<PreventRequestForgery>();
```

Bundle several into a `MiddlewareGroup` with `MiddlewareGroup::new().with(A).with(B)`.
Laravel's own middleware includes `Authenticate`, `RedirectIfAuthenticated`,
`RequireVerifiedEmail`, `PreventRequestForgery`, `TrimStrings`,
`ConvertEmptyStringsToNull`, and `TrustHosts`/`TrustProxies` (configure with
`middleware.trust_proxies([..])`).

## Requests

```rust
request.path();        // "/users/1"
request.url();         // "https://example.com/users/1"  (no query)
request.full_url();    // "https://example.com/users/1?tab=posts"
request.origin();      // "https://example.com"
request.host();        // "example.com"
request.is_secure();   // bool
request.ip();          // IpAddr
request.method();      // Method

request.header("user-agent");    // Option<&str>
request.bearer_token();          // Option<&str>
request.headers();               // HeaderMap

request.accepts(&["text/csv"]);              // bool
request.prefers(&["text/html", "text/markdown"]); // Option<&str>
request.wants_json();                        // bool
request.prefetch();                          // bool — skip side effects

request.cookie("theme");                     // decrypted on web routes
request.resembles("admin/*");                // bool
request.route("account");                    // Option<&str>
request.route_as::<u64>("user")?;            // typed, 404 on mismatch
request.current_route();                     // Option<Route>
request.route_is(users::show);               // bool
```

`full_url_with_query([("sort","name")])` and `full_url_without_query(["page"])` rewrite the
query string. Behind a load balancer, `ip`/`host`/`is_secure` describe the balancer until you
trust it as a proxy. Global middleware run before routing, so `current_route()` is `None`
there.

Input beyond a validated struct: `request.parse::<T>()?`, `request.json::<T>().await?`,
`request.content()`, `request.transform_input(..)`. In middleware you must load the body
before reading it.

## Responses

```rust
"Hello World"                          // plain text
Json(value)                            // application/json
view("about", data! { company => "Laravel" })
Html::raw(include_str!("../../resources/terms.html"))
inertia::render("Posts/Show", props! { post })
Created(post)                          // 201 + JSON
NoContent                              // 204
(StatusCode::ACCEPTED, "Queued")       // status + body
"Database unavailable".with_status(StatusCode::SERVICE_UNAVAILABLE)
view("feed", data! {}).with_header("content-type", "application/rss+xml")
view(..).with_headers([("cache-control", "no-store"), ("x-frame-options", "DENY")])
Redirect::back().with_cookie(("theme", "dark"))
Redirect::back().without_cookie("theme")
```

When branches return different types, return `Response` and call `.into_response()` on each
(use `laravel::Result<Response>` with `?`).

Redirects:

```rust
Redirect::to("/home/dashboard")
Redirect::back()
redirect!(posts::show, &post)                        // by handler
redirect!(posts::show, &post).with_query([("tab", "comments")]).with_fragment("reply")
Redirect::route(handler, params)                     // function form
Redirect::back().with("status", "Profile updated!")  // flash (web group only)
Redirect::intended(dashboard::show, ())              // after login
Redirect::to("/login").status(303);
Redirect::to("/new-home").permanent();               // 301
```

`File::download("storage/reports/q3.pdf").name("Q3 Report.pdf")` prompts a download;
`EventStream` serves server-sent events. Inertia turns `302` into `303` after
`PUT`/`PATCH`/`DELETE` automatically.

## Errors

Handlers returning `laravel::Result` can use `?` on anything implementing
`std::error::Error`; the default status is `500`.

```rust
laravel::abort!(404);
laravel::abort!(StatusCode::FORBIDDEN);
laravel::abort!(409, "The name `{}` is taken.", user.name);
User::find(id).await?.or_abort(404)?;
laravel::abort_if(post.user_id != user.id, 403)?;
laravel::abort_unless(user.is_admin, 403)?;
laravel::Error::msg("the import file has no header row");
laravel::abort_with(500, message);   // message shown to the client
```

Give an error type its own status with `#[derive(Status)]` + `#[status(409)]`, or map it in
`with_errors`:

```rust
Application::configure()
    .with_errors(|errors, _| {
        errors.status::<laravel::db::DatabaseError>(503);
    })
```

Add context for logs without leaking it to users:

```rust
Post::find_or_fail(id).await.with_context(|| format!("the post `{id}` can't be loaded"))?;
```

`ModelNotFound` carries `404`; `find_or_fail` therefore returns `404` for a missing row and
`500` for a real query failure.

## Rate limiting

```rust
use laravel::rate_limit::{self, Limit};

let limit = Limit::per_minute(5);
rate_limit::check(&key, limit).await??;   // verify capacity, no increment
rate_limit::hit(&key, limit).await?;      // count one attempt
rate_limit::clear(&key).await?;           // reset on success
```

`check` returns an error carrying the wait time when the limit is exhausted. Routes can also
be throttled declaratively with the middleware; `Limit::per_minute(..)`,
`Limit::per_hour(..)`, and per-client variants exist. The default `memory` store only
coordinates within one process — use `database` or `redis` for real limits.

Guides: <https://laravel.com/rust/docs/routing> ·
<https://laravel.com/rust/docs/handlers> ·
<https://laravel.com/rust/docs/middleware> ·
<https://laravel.com/rust/docs/requests> ·
<https://laravel.com/rust/docs/responses> ·
<https://laravel.com/rust/docs/errors> ·
<https://laravel.com/rust/docs/rate-limiting>
