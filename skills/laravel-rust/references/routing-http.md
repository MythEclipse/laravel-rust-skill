> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# Routing, handlers, middleware, and HTTP

Official guides: `routing`, `handlers`, `middleware`, `requests`, `responses`, `urls`,
`errors`, `rate-limiting`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Linking by URI string (`"/posts/42"`). ✅ Link by handler: `route!(posts::show, &post)?` — the compiler catches renames.
- ❌ Axum's `Form<T>`, `Json<T>`, or `Query<T>` for request input. ✅ Laravel's `Valid<T>`, `Query<T>` (`#[laravel::query]`), or `Request::parse`. Axum's extractors return plain text and skip your error handling, so users never see their validation errors.
- ❌ Putting `Request` or `Valid<T>` before another argument. ✅ They read the body, so they must be **last**. Add `#[debug_handler]` to find the offender.
- ❌ Assuming `GET` needs a separate `HEAD` route. ✅ A `GET` route already answers `HEAD`.
- ❌ Forgetting `without_middleware::<PreventRequestForgery>()` on webhooks. ✅ Stripe can't send a CSRF token; exclude the route (or put it in `src/routes/api.rs` — Laravel skips CSRF on stateless API requests, even with `stateful_api()`).
- ❌ Reading the body in middleware without loading it first. ✅ Call `request.load_input().await?` first — Laravel doesn't read a body until asked.
- ❌ Expecting `419 Page Expired` on CSRF failure. ✅ Since 0.3.0 it is `403` with `laravel::http::middleware::TokenMismatch` and an `X-CSRF-Error: token-mismatch` header.
- ❌ Registering a middleware that needs the session or the user globally. ✅ Global middleware run before routing and before `StartSession`; attach those to routes or the `web` group.
- ❌ Trying to `without_middleware` a global middleware. ✅ Global middleware run before Laravel knows which route matched — `replace` or `remove` it in `with_middleware` instead.
- ❌ Putting `public` cache headers on `web` routes. ✅ Only on routes outside the `web` group, like your API's — the `web` group sets cookies, and shared caches must not keep those responses.
- ❌ Building a `File` path from raw user input. ✅ Use a typed ID, look the path up in the database, or serve through a filesystem disk — `..` or a leading `/` reads arbitrary files.
- ❌ Reading signed-URL values with `Valid<T>` or `request.parse()`. ✅ The signature covers the URL, not the body — read route parameters, `Query<T>`, or `request.query()`.
- ❌ Expecting a fallback to catch a `POST` to a missing page. ✅ A fallback handles `GET` and `HEAD` only; other methods get `404` without running the fallback or its middleware.
- ❌ Hand-rolling a login rate limiter or expecting the login form to be unthrottled. ✅ Since 0.6.0 `attempt` and `validate` already allow five attempts per minute per login and client network — `.throttle(Limit::per_minute(n))` only changes it, and a throttled JSON login is `429`.
- ❌ Trusting every `X-Forwarded-*` header a proxy sends. ✅ Since 0.6.0 list the ones it sets with `trust_forwarded_headers([..])` — otherwise a client-supplied `X-Forwarded-Host` can pick the host in your generated URLs.

## Routing

```rust
use laravel::prelude::*;

pub fn routes(route: &mut Router) {
    route.get("/greeting", async || "Hello World");
    route.get("/users/{user}", users::show);
    route.post("/users", users::store);
}
```

A closure may ask for what it needs through its arguments — `route.get("/users/{user}", async |user: User| user.name)`
binds the model and answers `404` when no such row exists. Most routes point at a handler instead.

A route file is a function taking `&mut Router`. Register it in `src/app.rs`:

```rust
Application::configure()
    .with_routing(|routing, _| {
        routing
            .web(routes::web::routes)   // web group: sessions, encrypted cookies, CSRF
            .api(routes::api::routes);  // api group: stateless by default, prefixed /api
    })
```

Since 0.6.0 the `api` group is stateless **by default**: authenticate its requests with personal
access tokens (`auth.tokens()`, `Authenticate`), or call `middleware.stateful_api()` in
`with_middleware` so your own frontend's session cookie (with CSRF protection) authenticates
`src/routes/api.rs`. See `references/auth-sessions.md` for both. API requests that use a session
follow `PreventStaleDatabaseReads` when your `web` middleware group has it (0.7.0). Laravel still
skips CSRF checks on stateless API requests when `stateful_api()` is on.

`routing.routes(..)` registers a file in neither group — no session, no CSRF, no prefix, so you
choose its middleware yourself:

```rust
// src/app.rs
.with_routing(|routing, _| {
    routing
        .web(routes::web::routes)
        .api(routes::api::routes)
        .routes(routes::webhooks::routes);
})
```

```rust
// src/routes/webhooks.rs
use laravel::prelude::*;

use crate::http::handlers::webhooks;
use crate::http::middleware::verify_stripe_signature;

pub fn routes(route: &mut Router) {
    route.middleware(verify_stripe_signature).group(|route| {
        route.post("/webhooks/stripe", webhooks::stripe);
    });
}
```

You may call `web`, `api`, and `routes` more than once to split routes across files.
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

### Redirect routes

A route that only redirects needs no handler. The destination may reuse the old URI's
parameters, including a wildcard that captures the rest of the path:

```rust
route.redirect("/here", "/there");                                  // 302
route.permanent_redirect("/here", "/there");                        // 301
route.permanent_redirect("/posts/{post}", "/articles/{post}");
route.permanent_redirect("/blog/{*slug}", "https://blog.example.com/{*slug}");
```

`/blog/2026/hello-world` then redirects to `https://blog.example.com/2026/hello-world`.

### View and Inertia routes

```rust
route.view("/about", "about");
route.inertia("/pricing", "Pricing");
```

The view receives only the data shared with every view, and the page only your shared props.
For more data, write a handler. These routes and redirect routes have no handler to link to, so
link to them by URI.

### Listing your routes

`route:list` prints every route; `-v` adds middleware, `--json` prints JSON,
`--path=admin` / `--handler=users` filter.

### Parameters

```rust
route.get("/users/{user}", users::show);                 // Params<u64>
route.get("/posts/{post}/comments/{comment}", c::show);  // Params<(u64, u64)>
route.get("/files/{*path}", files::show);                // wildcard, keeps slashes
route.get("/archive/{year?}/{month?}", archive::show);   // optional, must be last
```

```rust
pub async fn show(Params(id): Params<u64>) -> String {
    format!("User {id}")
}

pub async fn show_comment(Params((post, comment)): Params<(u64, u64)>) -> String {
    format!("Comment {comment} on post {post}")
}
```

A parameter that doesn't parse into its type is a `404` — the type **is** the constraint.
Precedence when several routes match: fixed segment beats `{param}` beats `{*wildcard}`, so
`/users/create` reaches its own route even if `/users/{user}` was registered first.

Optional parameters can arrive as a named struct, which avoids mixing up `year`/`month`:

```rust
#[derive(Deserialize)]
pub struct ArchiveParams {
    year: Option<u16>,
    month: Option<u8>,
}

pub async fn show(Params(params): Params<ArchiveParams>) -> String { .. }
```

A tuple works too and is shorter for one or two parameters: `Params<(u16, Option<u8>)>` fits
`/archive/{year}/{month?}`.

Restrict to a fixed set by using an enum:

```rust
#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Category { Movies, Songs, Paintings }
```

With that handler on `/categories/{category}`, `/categories/songs` reaches it and
`/categories/podcasts` is a `404`.

### Models in route parameters

Taking the model as an argument binds it automatically — a missing row is a `404` before
the handler runs:

```rust
pub async fn show(post: Post) -> String { post.title }
```

`/blog/{post:slug}` binds by another column. Outside a handler's arguments (e.g. in
middleware) use `request.model("post").await?`. If the parent parameter name matches
neither the parent model nor a `#[belongs_to]` relationship, the child binds **without
scoping** — so name parameters after the relationship. Since 0.4.0 `request.bound().await?`
retrieves the model named after its type in snake case (`Post` → `{post}`, `BlogPost` →
`{blog_post}`) without naming the parameter, and when the handler binds both models but no
relationship connects them Laravel answers `500` naming both models (a plain non-model
parameter before the child still binds unscoped).

A handler may take a model **and** other parameters together: take the model as its own
argument and the rest through `Params` with a struct that names only the parameters you want.
For `/posts/{post}/comments/{sort}`:

```rust
#[derive(Deserialize)]
pub struct CommentParams {
    sort: String,
}

pub async fn index(post: Post, Params(params): Params<CommentParams>) -> String {
    format!("Comments on {}, sorted by {}", post.title, params.sort)
}
```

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

| Method | URI | Handler |
|---|---|---|
| `GET` | `/photos` | `photos::index` |
| `GET` | `/photos/create` | `photos::create` |
| `POST` | `/photos` | `photos::store` |
| `GET` | `/photos/{photo}` | `photos::show` |
| `GET` | `/photos/{photo}/edit` | `photos::edit` |
| `PUT`, `PATCH` | `/photos/{photo}` | `photos::update` |
| `DELETE` | `/photos/{photo}` | `photos::destroy` |

`single()` registers only `show`, `edit`, and `update` — a single resource may have any action
except `index`. `shallow()` keeps the parent in `index`/`create`/`store` but drops it from
`show`/`edit`/`update`/`destroy`, giving `/comments/{comment}`.

Since 0.6.0 the parameter follows new English singular rules: `caches` → `{cache}`, `media` →
`{medium}`, `data` → `{data}`, `lenses` → `{lens}` (it was `{cach}`, `{media}`, `{datum}`,
`{lense}`). Rename handler arguments that relied on the old name; the code still compiles.

Not every handler folder is a parent resource: `resource!(admin::users)` would route
`/admin/{admin}/users`. Import the module and add the prefix with a group instead:

```rust
use crate::http::handlers::admin::users;

route.prefix("/admin").group(|route| {
    resource!(users); // /admin/users, /admin/users/{user}, ...
});
```

`resource!` returns the resource's routes, so you may add middleware to all of them with
`middleware`, to some actions with `middleware_for`, and exempt some actions from a group's
middleware with `without_middleware_for`:

```rust
use laravel::auth::{Authenticate, RequireVerifiedEmail};
use laravel::routing::{Action, resource};

route.middleware(Authenticate).group(|route| {
    resource!(photos)
        .middleware_for(
            [Action::Store, Action::Update, Action::Destroy],
            RequireVerifiedEmail,
        )
        .without_middleware_for::<Authenticate>([Action::Index, Action::Show]);
});
```

### Route groups

Groups let many routes share attributes without repeating them. Groups nest: the inner group's
prefix is added after the outer group's, and the inner routes run both groups' middleware.

```rust
route.prefix("/admin").group(|route| {
    route.get("/users", admin::users::index); // Matches "/admin/users"
});

use laravel::auth::{Authenticate, RequireVerifiedEmail};

route.prefix("/admin").middleware(Authenticate).group(|route| {
    route.get("/", admin::dashboard);
    route.get("/billing", admin::billing).middleware(RequireVerifiedEmail);
});
```

Inside a group, a route runs its own middleware **after** the group's. To exempt one route from
one of the group's middleware, call `without_middleware` on that route — it also works on `web`
and `api` group middleware (like CSRF), and on a whole group when called before `group`:

```rust
route.prefix("/admin").middleware(Authenticate).group(|route| {
    route.get("/", admin::dashboard);
    route.get("/status", admin::status).without_middleware::<Authenticate>();
});
```

#### Domain routing

`domain` restricts a group to a host, and may capture part of the host as a parameter:

```rust
route.domain("admin.example.com").group(|route| {
    route.get("/dashboard", admin::dashboard);
});

route.domain("{account}.example.com").group(|route| {
    route.get("/users/{user}", users::show);
});
```

The second group matches `acme.example.com/users/42`, and **domain parameters come first**:

```rust
pub async fn show(Params((account, user)): Params<(String, u64)>) -> String {
    format!("User {user} on the {account} account")
}
```

Routes with a domain take precedence over routes without one; among domain routes the first one
registered wins, so register specific hosts before patterns like `{account}.example.com`.

When linking, pass the domain's parameters first, then the path's:
`route!(users::show, "acme", 42)?`.

> [!WARNING]
> In production Laravel only answers requests for the host in `APP_URL` and its subdomains. A
> domain route on another domain (`example.org` when `APP_URL` is `https://example.com`) needs
> that domain in `trust_hosts([..])`, or Laravel rejects its requests with a `400`.

#### Head metadata

`with_head` gives a route or group its head metadata, like its title:

```rust
use laravel::head::{Head, Robots};

route.get("/", welcome::show).with_head(Head::new().title("Welcome"));

route.with_head(Head::new().robots(Robots::None)).prefix("/admin").group(|route| {
    route.get("/dashboard", admin::dashboard).with_head(Head::new().title("Dashboard"));
});
```

When a route and its group set the same tag, the route's value wins. A handler may still change
any tag for its own page with `head::merge`.

### Fallback routes

Without a fallback, a request matching no route gets a `404` page. `fallback` defines the route
that handles those requests instead:

```rust
route.fallback(pages::not_found);
```

Your application's fallback, `async || laravel::abort(404)`, renders unknown pages with its
Inertia error page. A fallback runs its file's middleware group and handles **only** URIs under
that group's prefix — a fallback in `src/routes/api.rs` handles `/api/..`, the web fallback
handles everything else. You don't need an API fallback: Laravel already answers unknown URIs
under `/api` with a JSON `404`.

A fallback handles `GET` and `HEAD` only. Any other request to an unknown URI gets a `404`
without running the fallback or its middleware, so a `POST` to a missing page is a `404` rather
than a `403` from CSRF. Under `/api` that `404` is JSON too. Before a request reaches the
fallback, Laravel serves a matching file from `public`, if there is one.

### Form method spoofing

HTML forms only send `GET` and `POST`. To reach a `PUT`, `PATCH`, or `DELETE` route, add a hidden
`_method` field; Laravel uses its value as the request method:

```html
<form action="/posts/1" method="POST">
    <input type="hidden" name="_method" value="DELETE">
    {{ csrf_field() }}
</form>
```

In a form that uploads files, put `_method` **before** your file inputs. Inertia and other
JavaScript clients send real `PUT`/`PATCH`/`DELETE`, so they don't need `_method`.

### Accessing the current route

`request.route` returns a domain or path parameter as a string, or `None`:

```rust
if let Some(account) = request.route("account") {
    tracing::info!(account, "Serving an account page");
}

let user_id: u64 = request.route_as("user")?;   // 404 when it doesn't fit the type
```

`current_route` returns the matched route and `route_is` tells you whether a handler handles it:

```rust
if let Some(route) = request.current_route() {
    route.uri();     // "/users/{user}"
    route.handler(); // "app::http::handlers::users::show"
}

if request.route_is(users::show) { .. }
```

Global middleware run before routing, so `current_route()` is `None` there. Route middleware and
handlers see the matched route.

### CORS

Laravel answers cross-origin requests using the `cors` config section. By default any origin may
call routes under `api/*`. Edit `src/config/cors.rs` to change that:

```rust
// src/config/cors.rs
use laravel::config;
use laravel::config::cors::{Allowed, Cors};
use laravel::time::ToSpan;

#[config::section]
fn cors() -> Cors {
    Cors {
        paths: vec!["api/*".to_owned(), "webhooks/*".to_owned()],
        methods: Allowed::Any,
        origins: Allowed::only(["https://app.example.com"]),
        origin_patterns: Vec::new(),
        headers: Allowed::Any,
        exposed_headers: Vec::new(),
        max_age: Some(0.seconds().into()),
        credentials: true,
    }
}
```

| Field | What it allows | Default |
|---|---|---|
| `paths` | Paths that answer cross-origin requests, `*` is a wildcard | `api/*` |
| `origins` | Origins that may call you, `*` is a wildcard: `https://*.example.com` | any |
| `origin_patterns` | Regular expressions for other origins: `OriginPattern::new(r"https://pr-\d+\.preview\.dev")` | none |
| `methods` | Methods they may use | any |
| `headers` | Request headers they may send | any |
| `exposed_headers` | Response headers their JavaScript may read | none |
| `max_age` | How long browsers may cache a preflight's answer | none |
| `credentials` | Whether requests may carry cookies | `false` |

### The health route

```rust
.with_routing(|routing, _| {
    routing
        .web(routes::web::routes)
        .api(routes::api::routes)
        .health("/up");
})
```

`/up` responds `200` once the application has booted, and `503` if it couldn't (for example a
package's boot check failed). It runs before any middleware, so probes by IP work. It doesn't
check the database — query the database in a `booted` callback so the application won't start
while it's down:

```rust
use laravel::db;

Application::configure()
    .booted(async |_| {
        db::query!("SELECT 1").statement().await?;

        Ok(())
    })
```

### Linking

```rust
let url = route!(users::show, 1)?;         // http://localhost/users/1
let url = route!(posts::show, &post)?;     // fills from the model's route key
redirect!(comments::show, &post, &comment); // positional, URI order
```

Pass parameters positionally in URI order, or by name with `key = value`. Because links point at
handlers, changing a URI touches no link code, and renaming a handler is a compile error at
every `route!`/`redirect!` call. In a template, pass the handler's path as `route:list` prints
it: `{{ route("posts::show", post) }}`.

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

`Valid<T>` and `Request` both read the body, and a body is read once — so a handler takes only
one of them, last. A handler may also take any Axum extractor, but prefer Laravel's extractors
for the reasons in the anti-patterns above.

`#[debug_handler]` turns "this function can't handle requests" into a precise error pointing at
the offending argument. It only adds compile-time checks, so you may leave it in place.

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

Code before `next.run` runs before the handler; code after runs once the response exists. A
middleware that never fails may return `Response` instead of `laravel::Result<Response>`.

```rust
use std::time::Instant;

#[middleware]
pub async fn add_server_timing(request: Request, next: Next) -> Response {
    let started = Instant::now();

    let response = next.run(request).await;

    response.with_header("server-timing", format!("app;dur={}", started.elapsed().as_millis()))
}
```

### Middleware arguments

Middleware may take the same arguments a handler does — a service, a config section, a route
parameter, or the logged-in user — placed **before** `request`:

```rust
use laravel::auth::Auth;
use laravel::http::{Next, Request, Response, middleware};

#[middleware]
pub async fn log_user(
    auth: Auth<User>,
    request: Request,
    next: Next,
) -> laravel::Result<Response> {
    if let Some(user) = auth.user().await? {
        tracing::info!(user.id = user.id, path = request.path(), "Handling request");
    }

    Ok(next.run(request).await)
}
```

`log_user` can only find the user after the session has started, and global middleware run
before that. Register a middleware like this on your routes, or in the `web` group.

### Registration

```rust
// Global, in src/app.rs
.with_middleware(|middleware, _| {
    middleware.append(add_server_timing);   // or prepend(..)
})

// Only in some environments
.with_middleware(|middleware, config| {
    if config.app.debug {
        middleware.append(add_server_timing);
    }
})

// Per route or group
route.get("/profile", profile::show).middleware(Authenticate);
route.get("/billing", billing::show).middleware((Authenticate, RequireVerifiedEmail));
route.middleware((Authenticate, RequireVerifiedEmail)).group(|route| { .. });

// Into the framework's own groups
.with_middleware(|middleware, _| {
    middleware.web(|web| { web.append(add_server_timing); });
    middleware.api(|api| { api.prepend(ensure_token_is_valid); });
})
```

A tuple runs in the order listed. Bundle reusable sets into a `MiddlewareGroup`:

```rust
use laravel::http::MiddlewareGroup;

pub fn verified() -> MiddlewareGroup {
    MiddlewareGroup::new().with(Authenticate).with(RequireVerifiedEmail)
}

route.prefix("/billing").middleware(verified()).group(|route| { .. });
```

### Excluding middleware

```rust
use laravel::http::middleware::PreventRequestForgery;

route
    .post("/webhooks/stripe", webhooks::stripe)
    .without_middleware::<PreventRequestForgery>();

// Once for a whole group; nested groups skip it too
route.prefix("/webhooks").without_middleware::<PreventRequestForgery>().group(|route| {
    route.post("/stripe", webhooks::stripe);
    route.post("/github", webhooks::github);
});
```

To exclude a middleware you wrote with `#[middleware]`, pass its function as the type argument:
`without_middleware::<ensure_token_is_valid>()`. `without_middleware` can't exclude a **global**
middleware — global middleware run before Laravel knows which route matched.

### Ordering

1. The global middleware, on every request.
2. The `web` or `api` group, depending on the route file.
3. Middleware assigned to a route group containing the route; when nested, the outer group's
   run before the inner group's.
4. Middleware attached directly to the route's definition.

Within each step, middleware run in the order you added them; on the way out they see the
response in reverse order. Global middleware run before routing, so they also run for requests
that match no route, and before `StartSession` — they can't see the session or the logged-in
user.

### Middleware parameters

Some middleware need a value from the route that uses them. Put these parameters **after**
`next`:

```rust
use laravel::auth::Auth;
use laravel::http::{Next, Request, Response, middleware};

#[derive(Clone, Copy, PartialEq)]
pub enum Role {
    Editor,
    Admin,
}

#[middleware]
pub async fn ensure_role(
    auth: Auth<User>,
    request: Request,
    next: Next,
    role: Role,
) -> laravel::Result<Response> {
    let user = auth.user().await?;

    laravel::abort_unless(user.is_some_and(|user| user.role == role), 403)?;

    Ok(next.run(request).await)
}

route.put("/posts/{post}", posts::update).middleware(ensure_role(Role::Editor));
route.delete("/posts/{post}", posts::destroy).middleware(ensure_role(Role::Admin));
```

You don't pass `auth`, `request`, or `next` yourself. Laravel clones the parameters for each
request, so their types must implement `Clone`.

### Laravel's default middleware

These run in the order listed:

| Middleware | Where | What it does |
|---|---|---|
| Trusted proxies | Before all others | Removes `X-Forwarded-*` headers unless the request came through a trusted proxy. |
| `SecurityHeaders` | Global | Adds security headers to every response. |
| `TrustHosts` | Global | Rejects requests for hosts your application doesn't serve. |
| `HandleCors` | Global | Answers cross-origin requests to your API. |
| `SpoofMethods` | Global | Lets HTML forms send `PUT`, `PATCH`, and `DELETE`. |
| `TrimStrings` | Global | Trims whitespace from string input, except passwords. |
| `ConvertEmptyStringsToNull` | Global | Turns empty string input into `null`. |
| `EncryptCookies` | `web` | Encrypts the cookies you set, and decrypts them when they come back. |
| `StartSession` | `web` | Loads the session before the request and saves it after. |
| `PreventRequestForgery` | `web` | Rejects cross-site requests that change state. |

`replace` swaps in a differently configured middleware in the original's place, and `remove`
takes one out. Both search the global middleware and the `web` and `api` groups, and act in each
one where the middleware appears:

```rust
use laravel::http::middleware::{ConvertEmptyStringsToNull, PreventRequestForgery, TrimStrings};

.with_middleware(|middleware, _| {
    middleware.replace(PreventRequestForgery::new().except(["webhooks/*"]));
    middleware.replace(TrimStrings::except(["secret"]));
    middleware.remove::<ConvertEmptyStringsToNull>();
})
```

Your `with_middleware` closure runs after every package adds its middleware, so you may
`replace`/`remove` a package's middleware too.

### Trusting proxies

Behind a load balancer that terminates TLS, `X-Forwarded-*` describes the original request. Any
client can send those headers, so Laravel ignores them until you trust the proxy. Without a
trusted proxy, `request.ip()` is the balancer's address and URLs start with `http://`.

```rust
.with_middleware(|middleware, _| {
    middleware.trust_proxies(["10.0.0.0/8"]);
})
```

If you don't know the balancer's address, trust whichever proxy calls you with `"*"`; the client
IP is then the last address in `X-Forwarded-For` that isn't the proxy's own. On Laravel Cloud you
need no configuration — Laravel trusts the calling proxy as `"*"` does unless you list proxies
yourself.

> [!WARNING]
> With more than one proxy (a CDN in front of a load balancer), `"*"` reports the address of the
> proxy before the last one. List every proxy's network instead.

By default Laravel believes every `X-Forwarded-*` header a trusted proxy sends, including
`X-Forwarded-Host`, which replaces the request's host — a proxy that passes a client's
`X-Forwarded-Host` through would let the client choose the host in the URLs you generate. Since
0.6.0, list the headers your proxy sets with `trust_forwarded_headers`:

```rust
.with_middleware(|middleware, _| {
    middleware.trust_proxies(["10.0.0.0/8"]);
    middleware.trust_forwarded_headers(["X-Forwarded-For", "X-Forwarded-Proto"]);
})
```

Laravel removes the forwarded headers you leave out from every request. In this example,
`request.ip()` still returns the client's address, while `request.origin()` uses the host your
proxy sent in the `Host` header.

### Trusting hosts

Laravel builds absolute URLs (like password reset links) from the request's host, so a forged
`Host` header could point them elsewhere. In production Laravel answers only requests for the
host in `APP_URL` and its subdomains, and answers other hosts with `400 Bad Request`. In `local`
and `testing` it doesn't check hosts.

The list **replaces** the default, so include your `APP_URL`'s host too. `*.example.com` means
every subdomain of `example.com`, but not `example.com` itself:

```rust
.with_middleware(|middleware, _| {
    middleware.trust_hosts(["example.com", "*.example.com", "example.org"]);
})
```

### Security headers

Laravel adds two headers to every response, including error pages and static files in `public/`:

| Header | What it does |
|---|---|
| `X-Frame-Options: SAMEORIGIN` | Prevents other sites from embedding your pages in an `<iframe>`, while still allowing framing from your own origin. |
| `X-Content-Type-Options: nosniff` | Tells browsers to honor the `Content-Type` you send instead of guessing from the content. |

If a response already sets either header, Laravel keeps your value. If a reverse proxy or CDN
manages them, disable it with `middleware.remove::<SecurityHeaders>()`.

A page that must be embeddable elsewhere can't skip a global middleware with `without_middleware`,
so move `SecurityHeaders` into the groups instead:

```rust
use laravel::http::middleware::SecurityHeaders;

.with_middleware(|middleware, _| {
    middleware
        .remove::<SecurityHeaders>()
        .web(|web| { web.prepend(SecurityHeaders); })
        .api(|api| { api.prepend(SecurityHeaders); });
})
```

```rust
// src/routes/web.rs
route.get("/widget", widget::show).without_middleware::<SecurityHeaders>();
```

Moving it out of global means static files and `404` responses for unmatched routes lose the
headers.

### Limits

Every route limits body size and handling time. Each limit is a middleware, so you may set it
globally, on a group, or on a route; when set in several places, the setting closest to the
route wins.

A body read into memory (JSON or a form) may be up to **2 MB**; a multipart form, whose files
stream to disk, up to **16 MB**. A larger body gets `413 Content Too Large` before the route's
middleware and handler run, even when nothing reads it. A form may have at most 1,000 fields and
upload at most 20 files — raise those with `SERVER_MAX_INPUT_VARS` and
`SERVER_MAX_FILE_UPLOADS`. For a JSON body, the cumulative length of all keys (each counted with
the keys it's nested in) is capped at ten times the route's `LimitBody` (20 MB by default),
returning `413` if exceeded.

```rust
use laravel::http::middleware::{LimitBody, LimitUploads};

route.post("/videos", videos::store).middleware(LimitUploads::megabytes(500));
route.post("/imports", imports::store).middleware(LimitBody::megabytes(10));

.with_middleware(|middleware, _| {
    middleware
        .append(LimitBody::megabytes(8))
        .append(LimitUploads::megabytes(64));
})
```

Both have `bytes(..)` for an exact size and `none()` for routes that stream their body
themselves.

Handling a request may take up to **30 seconds**; a slower request gets
`503 Service Unavailable`.

```rust
use laravel::http::middleware::Timeout;

route.get("/reports/export", reports::export).middleware(Timeout::after(2.minutes()));
```

`Timeout::none()` removes the limit for long polls. The timeout stops once your handler returns,
so a streamed response may keep streaming past it.

### Cache headers

`CacheHeaders` lets browsers and CDNs cache a route's responses. Its methods are the
`Cache-Control` directives: `public`, `private`, `no_cache`, `no_store`, `must_revalidate`,
`immutable`, `max_age`, and `s_maxage`. With `etag`, a browser that already has a response's
contents gets a `304 Not Modified` without the body:

```rust
use laravel::http::middleware::CacheHeaders;

route
    .get("/pricing", pages::pricing)
    .middleware(CacheHeaders::new().public().max_age(5.minutes()).etag());
```

`CacheHeaders` changes only successful responses to `GET` and `HEAD`, so error pages are never
cached.

> [!WARNING]
> The `web` group sets cookies (including the session cookie), and shared caches shouldn't keep
> a response that sets cookies. Use `public` only on routes outside the `web` group.

### Tower layers

Laravel is built on Axum, so any Tower layer may be a middleware. Add the layer's crate to
`Cargo.toml` — for example `tower-http` with its `compression-gzip` feature — and wrap the layer
with `layer`:

```rust
use laravel::http::layer;
use tower_http::compression::CompressionLayer;

.with_middleware(|middleware, _| {
    middleware.append(layer(CompressionLayer::new()));
})
```

To remove a layer added this way, name the layer's type:
`middleware.remove::<CompressionLayer>()`.

## Requests

```rust
request.path();        // "/users/1"
request.url();         // "https://example.com/users/1"  (no query)
request.full_url();    // "https://example.com/users/1?tab=posts"
request.origin();      // "https://example.com"
request.host();        // "example.com"
request.is_secure();   // bool
request.ip();          // IpAddr
request.ip_network();  // IPv4 address or IPv6 network, e.g. "2001:db8::/64" (0.5.0)
request.method();      // Method

request.header("user-agent");    // Option<&str>
request.bearer_token();          // Option<&str>
request.headers();               // HeaderMap

request.accepts(&["text/csv"]);              // bool
request.prefers(&["text/html", "text/markdown"]); // Option<&str>
request.wants_json();                        // bool
request.prefetch();                          // bool — skip side effects

request.cookie("theme");                     // Option<String>, decrypted on web routes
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

### Headers

`header` returns `None` when the client didn't send it. `headers()` returns the request's
`HeaderMap`; a value may hold non-text bytes, so convert with `to_str`, which fails for those.
One name may carry several values (a repeated `Accept`), so read them all with `get_all`:

```rust
for (name, value) in request.headers() {
    tracing::info!(header = %name, value = value.to_str().unwrap_or("(not text)"), "Webhook header");
}

for value in request.headers().get_all("accept") { .. }
```

### Content negotiation

```rust
if request.accepts(&["text/csv"]) { .. }

match request.prefers(&["text/html", "text/markdown"]) {
    Some("text/markdown") => ([(header::CONTENT_TYPE, "text/markdown")], markdown).into_response(),
    _ => view("docs.page", data! { markdown }).into_response(),
}

if request.wants_json() {
    return Ok(Json(posts).into_response());
}
```

`prefers` follows the client's `Accept` order and quality values, returning `None` when the
client accepts none of your types. `wants_json` is true when the client's most-preferred type is
JSON. Browsers and some frontend libraries (including Inertia) send `Sec-Purpose: prefetch` or
`Purpose: prefetch`, which makes `prefetch` true — the user may never see that page, so skip
side effects like counting a view.

### Cookies

```rust
let theme = request.cookie("theme"); // Option<String>
```

On `web` routes cookies are encrypted, so `cookie` returns the decrypted value. If the browser
changed the value, it returns `None`.

### Input

`#[laravel::input]` plus `request.parse()` deserializes the body into a struct without validation
rules. For HTML forms it converts text fields into your struct's types (`age=42` → `u32`, a
checked checkbox's `"on"` → `true`); mark checkbox `bool` fields `#[serde(default)]` because
browsers omit unchecked ones, and wrap optional fields in `Option`. Nested fields deserialize
into nested structs and lists — `address[city]` fills `address.city`, `items[0][sku]` the first
item's `sku`.

```rust
#[laravel::input]
pub struct NewUser {
    name: String,
    email: String,
    #[serde(default)]
    subscribe: bool,
}

let user: NewUser = request.parse()?;
```

If the input doesn't fit the type, `parse` fails with an `InvalidInput` naming every wrong field,
and Laravel responds as it does to failed validation: a browser is redirected back to the form,
other clients get `422`.

`request.json::<T>()` deserializes the JSON body directly, so it can read a top-level array or a
single value that `parse` can't. A non-JSON body is a `400`; JSON that doesn't fit the type is a
`422` naming the field.

`request.content()` returns the exact bytes the client sent, before parsing or trimming — needed
to verify a webhook signature. It gives an empty value for a bodyless request and `None` for
`multipart/form-data`, because uploads are saved to disk rather than kept in memory:

```rust
let payload = request.content().or_abort(400)?;
let signature = request.header("stripe-signature").or_abort(400)?;
```

Query strings use a `#[laravel::query]` struct and `Query<T>`, which reads only the query string
and may appear in any argument position (it doesn't read the body). `#[laravel::query]` is
lenient for every field with a fallback (`Option<T>`, `#[default]`, `#[default = value]`) — a
blank or invalid parameter is dropped instead of failing the page. A field without a fallback is
required: missing, blank, or invalid gives `400 Bad Request` with an `InvalidInput` (an HTML
error page on `web` routes, JSON for JSON clients and `api` routes). When you already take
`Request`, call `request.query::<T>().await?`.

Old input: `request.old::<T>("name")` returns `None` when the field is absent, of the wrong type,
or the request has no session. To flash input yourself, `Redirect::back().with_input(&request)`.
Inertia apps don't need old input — the browser keeps the form.

### Input in middleware

A request doesn't read its body until something asks for it. Call `load_input` first, then
deserialize with `parse`:

```rust
use laravel::http::{Next, Request, Response, middleware};

#[laravel::input]
struct LoginAttempt {
    email: Option<String>,
}

#[middleware]
pub async fn log_login_attempts(
    mut request: Request,
    next: Next,
) -> laravel::Result<Response> {
    request.load_input().await?;

    let attempt: LoginAttempt = request.parse()?;
    tracing::info!(email = attempt.email, "Login attempt");

    Ok(next.run(request).await)
}
```

`transform_input` changes a field whenever it's read, without forcing the body to load; Laravel
runs the transform on the query string and on body fields once they're read — that's how
`TrimStrings` and `ConvertEmptyStringsToNull` work:

```rust
#[middleware]
pub async fn lowercase_emails(mut request: Request, next: Next) -> Response {
    request.transform_input(|input| {
        if let Some(Value::String(email)) = input.get_mut("email") {
            *email = email.to_lowercase();
        }
    });

    next.run(request).await
}
```

For a single field, prefer `#[transform(lowercase)]` / `#[transform(uppercase)]` on the struct.

### Files

Receive uploads as `UploadedFile` fields on a validated struct, with the rules on the field:

```rust
use laravel::http::UploadedFile;

#[laravel::input]
#[validate(authenticated)]
pub struct UpdateProfile {
    #[validate(required, max_length(255))]
    name: String,
    #[validate(image, max_kilobytes(2048))]
    avatar: Option<UploadedFile>,
}
```

`Option<UploadedFile>` for a file the user may leave out; `Vec<UploadedFile>` for a `multiple`
input named `photos[]`, in the order the user chose them. A form with uploads may be 16 MB and
20 files by default — give the route a `LimitUploads::megabytes(100)` middleware for bigger files,
and set `SERVER_MAX_FILE_UPLOADS` to allow more; either limit exceeded is a `413` before the
handler runs.

```rust
let name = avatar.client_name();          // "Taylor's photo.PNG"
let size = avatar.size();                 // In bytes
let content_type = avatar.content_type(); // Some("image/png")
let extension = avatar.extension();       // Some("png")

let bytes = form.contacts.bytes().await?; // whole file, for small files
let path = form.contacts.path();          // &Path, for libraries that read the file
```

`content_type` and `extension` come from the file's first bytes, not the name; text formats like
CSV have no signature, so both return `None` for them — validate those with `extensions("csv")`.

> [!WARNING]
> `client_name`, `client_extension`, and `client_content_type` return what the browser claimed.
> Never trust them to decide what a file is, and never use the client name as a path.

Uploads live in a temp directory and are deleted after the request. Keep one with `store`, which
gives it a unique random name, or `store_as` to choose the name; both return the path on the disk:

```rust
let path = avatar.store("avatars").disk("public").await?;
let path = avatar.store_as("avatars", "profile.png").disk("public").await?;
```

Without `.disk(..)` the default disk is used.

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

Any value implementing `IntoResponse` becomes a full response. `with_status` accepts a
`StatusCode` or a number, and on `View`/`Page` it keeps the concrete type. A header you attach
replaces an existing one of the same name, including defaults like a view's `Content-Type`.

When branches return different types, return `Response` and call `.into_response()` on each
(use `laravel::Result<Response>` with `?`):

```rust
pub async fn show(request: Request) -> Response {
    if request.wants_json() {
        return Json(report).into_response();
    }

    view("reports.show", data! { report }).into_response()
}
```

`Created(post).with_header("location", location)` turns `Created` into a `Response`, so that
handler returns `laravel::Result<Response>`.

### Redirects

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

Redirects are `302 Found` by default. `with_query` takes any `Serialize` value (key-value pairs
or a struct) and `with_fragment` scrolls to a section, producing `/posts/42?tab=comments#reply`.
`with` flashes to the session, so it only works on `web` routes; with Inertia use
`inertia::flash` instead. `Redirect::intended` sends the user to the URL `Authenticate` stored in
the session, falling back to the route you pass. Inertia turns `302` into `303` after
`PUT`/`PATCH`/`DELETE` automatically.

### Files

`File::download` prompts a download, `File::new` displays the file inline; both take a path
relative to the application's base path:

```rust
use laravel::http::File;

File::download("storage/reports/q3.pdf").name("Q3 Report.pdf")
File::new(format!("storage/invoices/{id}.pdf"))
File::new(format!("storage/avatars/{id}")).content_type("image/png") // no extension
File::download("storage/exports/tmp-users.csv").name("users.csv").delete_after_send()
```

Laravel sets `Content-Type` from the extension and supports conditional and range requests, so
browsers can cache and resume. A missing file is a `404`. `content_type` covers files stored
without an extension. `delete_after_send` removes a temporary file once it's sent.

For content generated in memory, use `Download`, which sets the content type from the filename;
`Download::try_stream` sends chunks as they're produced, and `Download::stream` takes a stream
that can't fail:

```rust
use laravel::http::Download;

let mut csv = String::from("name,email\n");
for user in users {
    csv.push_str(&format!("{},{}\n", user.name, user.email));
}
Download::new("users.csv", csv)

// Large export: each chunk is sent as produced
Download::try_stream("users.csv", User::query().cursor().map(|row| row.map(|user| format!("{},{}\n", user.name, user.email))))
```

### Streamed responses

```rust
use laravel::http::Streamed;

Streamed::channel(async |sender| {
    for step in ["Building", "Migrating", "Done"] {
        sender.send(format!("{step}\n")).await?;
    }

    Ok(())
})
```

The closure starts once the handler returns. When the client disconnects, Laravel drops the
closure at its current `.await` and `sender.send` fails without reporting, so `?` stops cleanly;
for async cleanup after a client leaves, move `sender` into `laravel::task::background` and wait
on `sender.closed()`. Any other error is reported and the response closed abruptly, so the client
can tell the stream was cut short. Streams are `text/plain` by default — chain
`.content_type("text/markdown")` for another type. An infallible `Stream` goes straight to
`Streamed::new`; `laravel::stream` re-exports `StreamExt` plus the `stream!` and `try_stream!`
macros.

`JsonStream` serializes and sends each item as it arrives, as a JSON array by default or wrapped
under a key:

```rust
use laravel::http::JsonStream;

JsonStream::try_new(User::query().cursor())              // [{"id":1,...},...]
JsonStream::try_new(User::query().cursor()).key("users") // {"users":[{...}]}
```

A mid-stream failure is reported and the response ended abruptly, so the client sees incomplete
JSON rather than a list that looks finished. `JsonStream::new` takes an infallible stream.

`EventStream` sends server-sent events (`text/event-stream`); each value may be text, `Json`,
`Html`, or a view, and arrives as an `update` event by default:

```rust
use laravel::http::sse::{Event, EventStream};

EventStream::channel(async move |sender| {
    sender.send(Json(json!({ "percent": export.percent }))).await?;
    Ok(())
})

sender.send(Event::new("export-progress", Json(json!({ "percent": 42 })))).await?;

EventStream::new(events).end_with(Event::new("done", "complete"));
EventStream::new(events).without_end_event();
```

When the stream runs out Laravel sends a final `update` event containing `</stream>`, which the
`@laravel/stream` hooks use to know the stream finished; a manual `EventSource` must close the
connection on it. While no events arrive, Laravel sends a comment every 15 seconds so proxies
don't close the connection. A closure that returns another error is reported and the stream ends
without the final `</stream>` event.

> [!NOTE]
> The session is saved after the handler returns and before the body is sent, so make session
> changes in the handler, not inside a producer closure.

### Responses of your own

Wrap a repeated response shape in a type implementing `IntoResponse`; it then also gains
`with_header`, `with_headers`, `with_cookie`, and `without_cookie`:

```rust
pub struct Accepted<T>(pub T);

impl<T: Serialize> IntoResponse for Accepted<T> {
    fn into_response(self) -> Response {
        (StatusCode::ACCEPTED, Json(self.0)).into_response()
    }
}
```

### Testing responses

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn the_feed_is_rss(app: Application) {
    app.get("/feed")
        .await
        .assert_ok()
        .assert_header("content-type", "application/rss+xml");
}

#[laravel::test]
async fn the_old_dashboard_redirects(app: Application) {
    app.get("/dashboard").await.assert_redirect_to("/home/dashboard");
}
```

Assertions chain off the awaited response; the testing guide covers status codes, headers,
cookies, redirects, JSON, and following redirects.

## URLs

`laravel::url` builds absolute URLs. During a request they use the request's scheme and host;
outside a request (a queued job, a console command) they use `APP_URL`, so set it to your public
URL in production or background links point at `http://localhost`.

```rust
use laravel::prelude::*;
use laravel::url;

route!(users::show, 1)?;            // "http://example.com/users/1"
route!(home::show)?;                // "http://example.com"
route!(comments::show, 1, 2)?;      // "http://example.com/posts/1/comments/2"
url::route(handler, params)         // the function form, for generic code
url::to("/about")                   // "http://example.com/about"; a full URL is returned unchanged
```

`route!` returns `laravel::Result` because the handler might not be routed or a required
parameter might be missing.

### Route parameters

Pass positional parameters in URI order, or by name with `key = value`. Named parameters may mix
models, numbers, and strings, and a name that doesn't match a placeholder is appended to the query
string. Quote keys that aren't Rust identifiers:

```rust
route!(users::index, page = 2)?;                  // "http://example.com/users?page=2"
route!(users::show, user = 1, tab = "posts")?;    // "http://example.com/users/1?tab=posts"
route!(users::index, "utm-source" = "newsletter")?;

// Optional parameters: omit them or pass None
route!(archive::show)?;                     // "http://example.com/archive"
route!(archive::show, 2026, 10)?;           // "http://example.com/archive/2026/10"
route!(archive::show, 2026, None::<u8>)?;   // "http://example.com/archive/2026"
```

### Domain parameters

For a route inside a domain group, `route!` builds the host from that domain. You must always
pass the domain's parameters — Laravel never infers them from the current request. Positional
parameters fill the domain placeholders first, then the path placeholders:

```rust
// "http://acme.example.com/users/42"
route!(users::show, "acme", 42)?;
route!(users::show, account = "acme", user = 42)?;
```

### Models and your own types

Pass a model reference and Laravel extracts its primary key, its custom `route_key`, or the column
named in the placeholder (like `slug` for `{post:slug}`). Strings, integers, UUIDs, and ULIDs work
out of the box; implement `RouteParam` for your own types:

```rust
use laravel::url::RouteParam;

impl RouteParam for Category {
    fn to_route_param(&self) -> String {
        match self {
            Self::Engineering => "engineering",
            Self::Design => "design",
            Self::Product => "product",
        }
        .to_owned()
    }
}

let url = route!(articles::by_category, Category::Engineering)?; // ".../articles/engineering"
```

### Package assets

`url::vendor_asset` takes a package's asset namespace and the file's path, and appends a hash of
the file so browsers fetch a fresh copy when it changes:

```rust
// "http://example.com/vendor/inspire/inspire.css?id=34b6aba934cd2bfe"
let url = url::vendor_asset("inspire", "inspire.css");
```

### The current URL

```rust
let current = request.url();                       // "http://example.com/users"
let with_query = request.full_url();               // "http://example.com/users?page=2"
let previous = request.session()?.previous_url();  // Some("http://example.com/dashboard")
```

`previous_url` on the session is the last page the user visited.

### Signed URLs

A signed URL appends a cryptographic `signature` to the query string, so Laravel can detect
tampering with a user ID or other parameter on a publicly accessible route.

```rust
use laravel::prelude::*;
use laravel::url;

// "http://example.com/unsubscribe/1?signature=…"
let url = url::signed_route(newsletter::unsubscribe, 1)?;

// Expires after a span, or at a specific moment
let url = url::temporary_signed_route(invoices::download, 30.minutes(), 42)?;
```

`url::signed_route` accepts the same parameters as `url::route`. Signing uses `APP_KEY`, so it
fails when `APP_KEY` isn't set, and signed URLs reserve the `signature` and `expires` query
parameters — don't use those names yourself.

To reject requests without a valid signature, assign the `ValidateSignature` middleware; it
responds `403` when the signature is missing, invalid, or expired:

```rust
use laravel::http::middleware::ValidateSignature;

route
    .get("/unsubscribe/{user}", newsletter::unsubscribe)
    .middleware(ValidateSignature);

// Allow tracking parameters on one route
route
    .get("/unsubscribe/{user}", newsletter::unsubscribe)
    .middleware(ValidateSignature::ignore(["utm_source", "utm_campaign"]));
```

To verify by hand, `request.has_valid_signature()` returns a `bool`:

```rust
pub async fn unsubscribe(request: Request) -> laravel::Result<Redirect> {
    laravel::abort_unless(request.has_valid_signature(), 403)?;

    Ok(Redirect::to("/"))
}
```

To ignore tracking parameters on every signed URL, list them in `APP_SIGNED_URL_IGNORE`
(comma-separated); `has_valid_signature()` ignores them too. Ignored parameters aren't covered by
the signature, so anyone can change them — never trust their values.

> [!WARNING]
> The signature covers the URL, not the request body. Read signed values from route parameters,
> or from the query string with `Query<T>` or `request.query()` — never from `Valid<T>` or
> `request.parse()`.

Behind a TLS-terminating balancer, trust the balancer as a proxy, or every request appears to
arrive over `http` and a URL signed for `https` fails its check.

A bad signature produces a generic `403`; the underlying error is `InvalidSignature`, which is
either `InvalidSignature::Expired` or `InvalidSignature::Incorrect`. Register a renderer to
respond differently:

```rust
use laravel::url::InvalidSignature;

.with_errors(|errors, _| {
    errors.render(|invalid: &InvalidSignature, _request, status| {
        if *invalid == InvalidSignature::Expired {
            return Some((status, "This link has expired. Please request a new one."));
        }

        None
    });
})
```

## Errors

Error handling is configured for you: a handler's error becomes JSON for API clients and an
error page for browsers, and server failures are also logged. Configure reporting and rendering
with `with_errors` in `src/app.rs`.

### Debug mode

`APP_DEBUG` controls how much detail a server failure exposes. With `APP_DEBUG=true` browsers get
a debug page showing the error, where it happened, its chain of causes, and the incoming request,
and JSON responses include the error's type, file, and line. With `APP_DEBUG=false` failure
messages are replaced with `"Server Error"` — the only exception is a failure raised with
`abort_with`, which includes its message in JSON responses.

> [!WARNING]
> Always set `APP_DEBUG=false` in production. The debug page exposes stack traces, request data,
> and internal messages.

### Returning errors

Handlers returning `laravel::Result` can use `?` on anything implementing
`std::error::Error` (and on `anyhow::Error`); the default status is `500`.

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

`Error::msg` is a `500` failure: the message is logged and users see `"Server Error"` outside
debug mode. Use `abort_with(500, message)` when the message should reach the client.

An error type is any struct or enum implementing `std::error::Error`; new applications include
`thiserror`, whose `#[error("...")]` defines the message and may interpolate fields by name or
position. `#[from]` lets `?` convert an inner error into your variant and keeps it as the cause.

Give an error type its own status with `#[derive(Status)]` + `#[status(409)]` — on an enum, each
variant may carry its own status and any variant without one defaults to `500`. The status may be
a number or a `StatusCode` constant:

```rust
use laravel::errors::Status;

#[derive(Debug, thiserror::Error, Status)]
#[error("This time slot is already booked")]
#[status(409)]
pub struct BookingConflict;
```

You can't derive `Status` on a type from another crate; map it in `with_errors`, which also
overrides a derived status (including a package's):

```rust
Application::configure()
    .with_errors(|errors, _| {
        errors.status::<laravel::db::DatabaseError>(503);
    })
```

For a single error, wrap it at the point you return it:
`return Err(laravel::Error::new(409, BookingConflict));`

Add context for logs without leaking it to users — the context becomes the outer message and the
original error its cause, and the error keeps its type, location, and status code:

```rust
let license = tokio::fs::read_to_string("license.txt")
    .await
    .context("the license can't be read")?;

Post::find_or_fail(id).await.with_context(|| format!("the post `{id}` can't be loaded"))?;
```

Context is logged, reported, and shown on the debug page, but omitted from normal responses, so
you may include IDs or tenant names. A `404` with context still responds `"Not Found"`.

Any error may carry response headers, included whether it renders as JSON or HTML. `abort` and
`abort_with` build an `Error` without returning it, so you may attach headers first:

```rust
return Err(laravel::abort(429).with_header("retry-after", "60"));
```

`ModelNotFound` carries `404`; `find_or_fail` therefore returns `404` for a missing row and
`500` for a real query failure.

### Invalid input

When a handler discovers a problem the validation rules can't express, return an `InvalidInput`
with `invalid!`. Laravel treats it as a failed validation: a browser is redirected back with the
errors and old input, an API client gets `422` with `{"message": .., "errors": {"email": [..]}}`.

```rust
use laravel::validation::invalid;

invalid!(email => "That email is already invited.");
```

### Failures and expected outcomes

- **Failures** have a `5xx` status. Laravel reports them by logging the error and passing it to
  your reporters, and hides the internal message unless you raised it with `abort_with`.
- **Expected outcomes** have any non-`5xx` status, usually `4xx`. Laravel doesn't report them.
  JSON responses include the error's message; HTML error pages display its status.

### Reporting and carrying on

Sometimes a failure shouldn't break the request. `laravel::report` logs the error with the
request's context and passes it to your reporters, then your handler continues. The HTTP client
returns `Ok(response)` for `4xx`/`5xx` by default, so call `.ensure_successful()` first — it turns
any non-2xx status into `Error::Status`:

```rust
let recommendations = client::get(url)
    .ensure_successful()
    .await
    .and_then(|response| response.json::<Vec<serde_json::Value>>())
    .unwrap_or_else(|error| {
        laravel::report(error);

        Vec::new()
    });
```

`report` skips expected outcomes, so `laravel::report(laravel::abort(404))` does nothing.

### Panics

A handler panic is caught, logged with the file and line, and rendered as a `500` while the
application keeps serving other requests. Still, return `Result` errors for anticipated failures
and reserve panics for bugs.

### Error pages

Requests that want JSON, plus every request to an `api` route, receive `{"message": "Not Found"}`;
all others receive an HTML page. The JSON `"message"` comes from the error that set the status —
from `abort!`, `abort_with`, or `#[error("...")]` on a type deriving `Status`. A missing model
produces `ModelNotFound`'s message naming the model and key; server failures return
`"Server Error"` unless debug mode is on or you used `abort_with`.

HTML pages display the status code and reason phrase, whether debug mode is on or off. A `403`
page displays the error's message instead, so a policy denial can explain itself. With debug mode
on, server failures render the debug page.

Customize a page with a view named after the status code, like `resources/views/errors/404.html`,
or add fallbacks at `errors/4xx.html` and `errors/5xx.html`. Each view receives `status` and
`message`:

```html
{% extends "layouts.app" %}

{% block content %}
    <h1>{{ status }}</h1>
    <p>{{ message }}</p>
{% endblock %}
```

With Inertia, return a component name from `HandleInertiaRequests`'s `error_page`; it receives an
`error` prop holding `status` and `message`, plus your shared props:

```rust
use laravel::inertia;

impl inertia::Middleware for HandleInertiaRequests {
    fn error_page(&self) -> Option<&str> {
        Some("Error")
    }
}
```

### Customizing the error handler

`with_errors` receives the `Errors` builder and your configuration, so you may register
reporters conditionally:

```rust
Application::configure()
    .with_errors(|errors, config| {
        errors.report(|error: &PaymentError| {
            // Send the error to your error tracker...
        });

        errors.report_all(|error| {
            // Send every failure to your error tracker...
        });

        errors.dont_report::<client::Error>();
        errors.dont_flash(["ssn", "card.number", "card.cvc"]);
    })
```

`report` targets one type; `report_all` receives every failure as a `laravel::Error`. Laravel logs
every failure at the `error` level, so a tracker with a `tracing` layer (like Sentry) needs no
reporter. Since 0.4.0 stack traces are captured only when `APP_DEBUG=true`; enable
`errors.capture_backtraces(true)` inside `with_errors` to collect them in production for
`report_all` reporters, which read frames with `error.frames()` (structured `function`, `file`,
`line`, `column`, `in_app`, most recent call first, or a single frame from `location()`). Only
`5xx` failures and caught panics are captured (`4xx` are skipped), and traces never appear in
HTTP responses while `APP_DEBUG=false`; add `debug = "line-tables-only"` under
`[profile.release]` for file names and line numbers. `dont_report` keeps expected failures out
of logs and reporters — ignored errors still render normally. `dont_flash` excludes extra sensitive fields from old input with dot notation;
`password`, `password_confirmation`, and `current_password` are never flashed.

On Laravel Cloud, turning on error monitoring for an environment sets the
`LARAVEL_CLOUD_ERROR_MONITORING` variable, which turns `capture_backtraces` on without a code
change and sends every reported failure to the environment's Issues page with its stack trace and
what was running (a request's method, URL, route, and headers, or a command's name and command
line).

`render` renders a type your own way. It receives the error, the request, and the status, and
returns `Option<Response>`; `None` falls back to Laravel's rendering. Laravel sends exactly what
you return, so include the status or the response is `200 OK`:

```rust
errors.render(|error: &PaymentError, request, status| {
    let PaymentError::Declined { reason } = error else {
        return None;
    };

    if request.wants_json() {
        let body = json!({ "message": error.to_string(), "reason": reason });

        return Some((status, Json(body)).into_response());
    }

    let page = request.inertia()?.render("Billing/CardDeclined", props! { reason => reason });

    Some((status, page).into_response())
});
```

`respond` adjusts **every** rendered error response:

```rust
errors.respond(|response, _error, _request| {
    response.with_header("cache-control", "no-store")
});
```

Since 0.4.0 `response.with_body(Json(..))` replaces the body while keeping the status and headers
such as `Retry-After`, `errors::public_message(error)` gives the client-safe message (no developer
context or internal details outside debug mode), and `response.error()` inside route middleware
returns `Some(&laravel::Error)` when the error handler rendered the response (unmatched `404`/`405`
skip route middleware). Together they format every API error to one schema, e.g. RFC 7807
Problem Details:

```rust
use laravel::errors;
use laravel::validation::InvalidInput;

errors.respond(|response, error, request| {
    if !request.expects_json() {
        return response;
    }

    let status = response.status();

    let mut body = json!({
        "type": "about:blank",
        "title": status.canonical_reason().unwrap_or("Error"),
        "status": status.as_u16(),
        "detail": errors::public_message(error),
    });

    if let Some(invalid) = error.downcast_ref::<InvalidInput>() {
        body["errors"] = json!(invalid);
    }

    response
        .with_body(Json(body))
        .with_header("content-type", "application/problem+json")
});
```

Packages configure their own errors through `app.errors()` in a service provider's `register`
method, using the same builder. Your `with_errors` runs after every provider, so your status
mappings override a package's and your renderers run first (`None` falls back to the package's).

### Inspecting errors

Inside reporters, responders, and tests:

| Method | Returns |
|---|---|
| `status()` | Its status code (for example, `StatusCode::PAYMENT_REQUIRED`). |
| `is::<PaymentError>()` | Whether it's a `PaymentError`. |
| `downcast_ref::<PaymentError>()` | The underlying `PaymentError`, if it is one. |
| `chain()` | Its context messages, followed by the error and its causes. |
| `location()` | Where it was created (for example, `src/http/handlers/orders.rs:42:31`). |
| `frames()` | Structured stack `Frame`s (`function`, `file`, `line`, `column`, `in_app`), most recent first (0.4.0); since 0.6.0 the list starts at the `?` that converted the error or the line that panicked. |

### Testing errors

Each test response retains the error it was rendered from, so assert on types rather than HTML
text: `assert_error` checks the rendered error's type, `assert_reported` and `assert_not_reported`
check whether a type was reported (including via `laravel::report`), and `assert_nothing_reported`
verifies no failure was reported at all:

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn a_declined_card_is_a_payment_error(app: Application) {
    app.post("/checkout")
        .await
        .assert_payment_required()
        .assert_error::<PaymentError>()
        .assert_nothing_reported();
}

#[laravel::test]
async fn products_show_without_recommendations(app: Application) -> laravel::Result<()> {
    let _http = client::fake()
        .with("recommendations.example.com/*", client::failed_connection());

    app.get(format!("/products/{}", product.id))
        .await
        .assert_ok()
        .assert_reported::<client::Error>();

    Ok(())
}
```

## Rate limiting

```rust
use laravel::rate_limit::{self, Limit};

let limit = Limit::per_minute(5);
rate_limit::attempt(&key, limit).await??; // count one attempt (check first so concurrent requests can't slip past)
rate_limit::clear(&key).await?;           // reset on success
```

For limits that count only failed attempts (e.g. coupon codes) call `rate_limit::check(&key, limit)`
(verify capacity without incrementing) and `rate_limit::hit(&key, limit)` only on failure. For a
login form use `auth.attempt(..)` (see auth-sessions): since 0.6.0 `attempt` and `validate` allow
**five attempts per minute** per login and client network without any setup, clear the count on
success, and report the wait as a validation error (`429` for JSON clients since 0.6.0). Call
`.throttle(limit)` only to change that number; use `rate_limit::attempt`/`clear` yourself only for
your own limits.

Attempts are tracked in your default cache store. Memory, database, and Redis all support rate
limiting; the memory store is local to one process and resets on restart, so use it only for
local development and tests. In production use database or Redis so counters survive deploys and
are shared across servers.

### Throttling routes

```rust
use laravel::http::middleware::Throttle;

route.post("/messages", messages::store).middleware(Throttle::per_minute(60));

// Every API route
.with_middleware(|middleware, _| {
    middleware.api(|api| { api.append(Throttle::per_minute(60)); });
})
```

`Throttle` offers `per_second`, `per_minute`, `per_hour`, `per_day`, and `per` with a custom span
(`Throttle::per(100, 5.minutes())`), plus `Throttle::new(limit)` from a `Limit`. Exceeding the
limit is a `429 Too Many Requests` and the handler never runs.

Limits don't reset all at once: Laravel uses a token bucket, so a client can burst through its
allowance and then regains capacity steadily — with 60 per minute, a client that sends 60 in a few
seconds makes its next request roughly a second later, and one more each second after that.

Routes configured with the same limit **share** a counter per client; a client that exhausts
`per_minute(60)` on one route has also exhausted it on any other route with that limit. Give the
throttle a bucket name to isolate a route under its own counter:

```rust
route
    .post("/uploads", uploads::store)
    .middleware(Throttle::per_minute(60).bucket("uploads"));
```

If a route sits in several groups that each define a throttle, every throttle evaluates it. To
exclude a route from an inherited throttle:

```rust
route.get("/status", status::show).without_middleware::<Throttle>();
```

### How requests are counted

Each client gets its own counter. Authenticated users are keyed by user ID, so all their requests
share one limit across devices and IPs; guests are keyed by the client address as resolved by
your trusted proxies. Since 0.5.0 each IPv4 address gets its own limit, while IPv6 addresses on
the same `/64` network share one, so changing addresses within that network doesn't reset the
count. Build custom keys from `request.ip_network()` to get the same behavior. The user is
resolved from the session or from a request guard like `ApiTokens`, and request guards
authenticate inside `Authenticate::via`, so attach `Throttle` **after** it:

```rust
route
    .get("/api/me", users::me)
    .middleware(Authenticate::via::<ApiTokens>())
    .middleware(Throttle::per_minute(60));
```

### Several limits

Chain extra limits with `and`; a request must satisfy every one:

```rust
use laravel::http::middleware::Throttle;
use laravel::rate_limit::Limit;

route
    .prefix("/exports")
    .middleware(Throttle::per_minute(10).and(Limit::per_day(100)))
    .group(|route| { .. });
```

### One limit for every client

`global` shares one counter across every client; give it a bucket name so it doesn't collide:

```rust
route
    .post("/signups", signups::store)
    .middleware(Throttle::per_minute(1_000).bucket("signups").global());
```

### Choosing a limit per request

When the limit depends on the caller, write a `#[middleware]` function that builds a `Throttle`
and delegates to its `handle` method. `by` chooses who the counter tracks in place of the
authenticated user or IP:

```rust
use laravel::http::middleware::Throttle;
use laravel::http::{Middleware, Next, middleware};

#[middleware]
pub async fn throttle_api(
    auth: Auth<User>,
    request: Request,
    next: Next,
) -> laravel::Result<Response> {
    match auth.user().await? {
        Some(user) => {
            let team = Team::find_or_fail(user.team_id).await?;

            Throttle::per_minute(team.api_requests_per_minute)
                .by(format!("team:{}", team.id))
                .handle(request, next)
                .await
        }
        None => Throttle::per_minute(10).handle(request, next).await,
    }
}
```

`bucket` names the feature or group of routes being counted, `by` chooses the tracked key, and
`global` shares one counter. You may combine `bucket` and `by` to keep separate counters per
feature for the same key.

### Responses

Every response from a throttled route carries `X-RateLimit-Limit` and `X-RateLimit-Remaining`;
an over-limit request gets `429` with a `Retry-After` in seconds. The `429` comes from a
`TooManyAttempts` error, so Laravel renders JSON for API requests and an error page for browsers.
Register a renderer for `TooManyAttempts` to customize it — the rate limit headers are still
attached:

```rust
use laravel::rate_limit::TooManyAttempts;

.with_errors(|errors, _| {
    errors.render(|error: &TooManyAttempts, request, status| {
        let seconds = error.retry_after().as_secs().max(1);

        Some(
            request
                .inertia()?
                .render("Errors/TooManyAttempts", props! { seconds => seconds })
                .with_status(status),
        )
    });
})
```

### Limiting your own code

Each `laravel::rate_limit` function takes a key string identifying what you're limiting. `attempt`
records an attempt and returns a nested result: the outer `Result` reports cache errors, the inner
returns `Ok(Quota)` or `Err(TooManyAttempts)`, so `??` produces the same `429` as `Throttle`:

```rust
rate_limit::attempt(&format!("messages:{}", user.id), Limit::per_minute(5)).await??;
```

Because each key tracks one counter, use distinct keys to enforce multiple windows on one action.

Inside a queued job, propagating `TooManyAttempts` with `??` releases the job back onto the queue
until the limit allows it, instead of failing:

```rust
#[job(retry_for = 1.hours())]
impl SendNewsletter {
    async fn handle(self) -> laravel::Result<()> {
        rate_limit::attempt("newsletter", Limit::per_second(14)).await??;

        Ok(())
    }
}
```

Because a rate-limited job may be released many times, configure `retry_for` rather than a fixed
`tries` count; if the next slot falls past the window, the job fails immediately with
`TooManyAttempts`. Add `max_errors` to cap genuine failures. To behave differently on a limit
(for example deleting the job), match the inner result instead of using `??`:

```rust
match rate_limit::attempt("newsletter", Limit::per_second(14)).await? {
    Ok(_) => { /* Send the newsletter... */ }
    Err(_) => attempt.delete(),
}
```

### Testing rate limits

Each test runs with an isolated application and in-memory cache, so counters never leak between
tests. Travel forward in time instead of sleeping:

```rust
use laravel::rate_limit::TooManyAttempts;
use laravel::testing::prelude::*;

#[laravel::test]
async fn messages_are_throttled(app: Application) {
    for _ in 0..60 {
        app.post("/messages").await.assert_ok();
    }

    app.post("/messages")
        .await
        .assert_status(429)
        .assert_header("x-ratelimit-remaining", "0")
        .assert_error::<TooManyAttempts>();

    app.travel(2.minutes());

    app.post("/messages").await.assert_ok();
}
```

Test requests originate from `127.0.0.1` by default. Use `with_ip` to simulate guest clients, or
`acting_as` to test per-user limits:

```rust
app.post("/messages").with_ip([203, 0, 113, 7]).await.assert_ok();

app.post("/messages").acting_as(&user).await.assert_ok();
```

Guides: <https://laravel.com/rust/docs/routing> ·
<https://laravel.com/rust/docs/handlers> ·
<https://laravel.com/rust/docs/middleware> ·
<https://laravel.com/rust/docs/requests> ·
<https://laravel.com/rust/docs/responses> ·
<https://laravel.com/rust/docs/urls> ·
<https://laravel.com/rust/docs/errors> ·
<https://laravel.com/rust/docs/rate-limiting>
