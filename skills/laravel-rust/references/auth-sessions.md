> Verified against the laravel-rust 0.5.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-25 — re-verify before relying on signatures if the project pins a different 0.5.x.

# Authentication, authorization, sessions, and security

Official guides: `authentication`, `authorization`, `session`, `cookies`, `csrf`,
`hashing`, `passwords`, `verification`, `encryption`, `social-login`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Hand-rolling login state in session keys. ✅ Derive `Authenticatable`, register `auth.session::<model::Users<User>>()`.
- ❌ Writing a `Users` provider for a model. ✅ `model::Users` is the provider for any model deriving `Authenticatable`; implement `UserProvider` only for non-model sources.
- ❌ Serializing `PasswordHash` or `RememberToken`. ✅ Neither implements `Serialize`, so the model won't compile until you `#[serde(skip)]` both — which is exactly what keeps them out of responses.
- ❌ Comparing passwords or hashing by hand. ✅ `hash::make` / `hash::check`; `create!`/`update!` hash plain passwords assigned to `PasswordHash` columns automatically.
- ❌ Storing third-party tokens in plaintext. ✅ `crypt::encrypt_string` or `Encrypted<T>`; decryption tries `APP_KEY` then each `APP_PREVIOUS_KEYS` entry, so rotation stays readable.
- ❌ Logging in without rotating the session ID (fixation). ✅ `attempt` regenerates it for you; a custom flow calls `session.regenerate()` on login and `session.invalidate()` on logout.
- ❌ Taking `Session` on a route outside the `web` group. ✅ Only `web` runs `StartSession`; elsewhere the request fails with a server error — use `request.session()` if the route might not have one.
- ❌ Guarding admin routes with an inline check per handler. ✅ `Authenticate` middleware, or `Authenticate::via::<MyGuard>()` for stateless auth.
- ❌ Expecting `419 Page Expired` on CSRF failure. ✅ Since 0.3.0 it is `403` with an `X-CSRF-Error: token-mismatch` header.
- ❌ Hiding an **Edit** button and calling it authorization. ✅ A hidden button doesn't protect the endpoint — the handler must still call `authorize`.
- ❌ Linking a social account by `profile.email`. ✅ Link only by `profile.verified_email()`, which returns an address the provider confirmed.
- ❌ `async fn user(&self, request: &Request)` in a `RequestGuard`. ✅ Since 0.4.0 it takes `request: &mut Request` so a guard can attach verified credentials (token scopes) to `request.extensions_mut()`.
- ❌ Hand-rolling a login rate limiter around `attempt`. ✅ Since 0.4.0 call `auth.attempt(..).throttle(Limit::per_minute(5))`.
- ❌ Using the `memory` cache store for password resets on multiple servers. ✅ Reset tokens live in the default cache; use `database` or `redis` when you run more than one server.
- ❌ Filtering by an encrypted column. ✅ Ciphertext differs on every write, so `User::github_token.eq(..)` won't compile — store a one-way hash in a separate indexed column and query that.

## User type

```rust
use laravel::auth::{Authenticatable, RememberToken};
use laravel::hash::PasswordHash;
use laravel::model::model;
use laravel::time::Timestamp;

#[model]
#[derive(Authenticatable)]
pub struct User {
    pub id: u64,
    pub name: String,
    pub email: String,
    pub email_verified_at: Option<Timestamp>,
    #[serde(skip)]
    pub password: PasswordHash,
    #[serde(skip)]
    pub remember_token: Option<RememberToken>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}
```

The derive reads ID, password hash, and remember token from the `id`, `password`, and
`remember_token` fields. Login is by email unless a field carries `#[auth(username)]` — then the
field's name must match your login form's field, because that's where a failed attempt's error
goes. The `users` table needs a `password` column and a nullable `remember_token`
(`table.remember_token()`).

## Setting up

New applications ship a `User` model, a `users` migration, and the session guard registered in
`src/app.rs`; login, registration, and logout routes are yours to write. Register the guard:

```rust
use laravel::model;

use crate::models::User;

Application::configure()
    .with_auth(|auth, _| {
        auth.session::<model::Users<User>>();
    })
```

The session guard keeps the logged-in user's ID in the session and asks the provider for the user
on each request; `model::Users` finds users by email (or the `#[auth(username)]` column) using the
model's queries. One session guard per application for one user type. For admins, store the role
on `User` and check it in a policy. To block specific accounts, reject them in a middleware or
check account status during login.

### Marking pages

Laravel needs to know which routes serve a few core authentication pages so it can redirect
guests to your login form and build password reset and verification links. The attribute doesn't
change the handler — route and link to it as usual — and you only annotate the pages your
application uses:

```rust
#[laravel::auth::page(login)]            // Authenticate sends guests here
#[laravel::auth::page(home)]             // RedirectIfAuthenticated sends users here
#[laravel::auth::page(reset_password)]   // password reset email link
#[laravel::auth::page(verification_notice)]  // RequireVerifiedEmail sends unverified users here
#[laravel::auth::page(verify_email)]     // the handler that verifies the email
```

## Logging in and out

```rust
#[laravel::input]
#[validate(anyone)]
pub struct Login {
    #[transform(lowercase)]
    #[validate(required, email)]
    pub email: String,
    #[validate(required)]
    pub password: Password,
    #[serde(default)]
    pub remember: bool,
}

pub async fn login(auth: Auth<User>, Valid(form): Valid<Login>) -> laravel::Result<Redirect> {
    auth.attempt(&form.email, &form.password)
        .remember(form.remember)
        .await?;

    Ok(Redirect::intended(dashboard::show, ()))
}
```

Declare password fields as `laravel::hash::Password` rather than `String`: its debug output is
`Password([redacted])`, so the plain text stays out of your logs, and it fails validation on the
field when a password is longer than bcrypt's 72-byte limit instead of returning a `422` from
`make`.

On success `attempt` regenerates the session ID, stores the user, and returns it. On failure it
returns a validation error: a browser goes back to the form with "These credentials do not match
our records." on the `email` field (or the `#[auth(username)]` field), and a JSON client gets
`422`. When you raise `BCRYPT_ROUNDS`, `attempt` automatically rehashes the password with the new
work factor on the next login.

`remember(true)` issues an encrypted cookie valid for **400 days** (or the lifetime set with
`remember_for`) that signs the user back in after their session expires. Since 0.4.0 Laravel
checks the expiration date inside the cookie, so cookies issued by 0.3 do not carry one and
remembered users must sign in again once their session expires. To check whether the current
request was authenticated from the remember cookie rather than the session, call
`auth.via_remember().await?`. To shorten the lifetime, set it on the guard:

```rust
use laravel::time::ToSpan;

Application::configure()
    .with_auth(|auth, _| {
        auth.session::<model::Users<User>>().remember_for(30.days());
    })
```

### Throttling logins

```rust
use laravel::auth::Auth;
use laravel::prelude::*;
use laravel::rate_limit::Limit;

pub async fn login(auth: Auth<User>, form: Valid<Login>) -> laravel::Result<Redirect> {
    auth.attempt(&form.email, &form.password)
        .remember(form.remember)
        .throttle(Limit::per_minute(5))
        .await?;

    Ok(Redirect::intended(dashboard::show, ()))
}
```

`throttle(limit)` counts each attempt **before** checking the password and clears the count when
the user logs in. Reaching the limit returns a validation error on the login field telling the
user how many seconds to wait (five per minute = one attempt back every 12 seconds). The key
ignores case, accents, and surrounding whitespace in the email/username and includes the client
network: since 0.5.0 an IPv4 address or an IPv6 `/64` network, so rotating addresses within the
network doesn't reset the count. For a custom key or a `429` instead, use
`rate_limit::{attempt, clear}` (or `check`/`hit` when only failed attempts should count) from the
rate-limiting guide; build the key from `request.ip_network()` to match.

### Other login paths

| Task | Call |
|---|---|
| Log in a user you already have | `auth.login(&user).await?` (also `.remember(bool)`) |
| Verify without logging in | `let Some(user) = auth.validate(&email, &password).await? else { .. }` |
| Fail with a field error | `invalid!(email => "These credentials do not match our records.")` |
| Log out | `auth.logout().await?` |
| Log out this device only | `auth.logout_current_device().await?` |
| Log out other devices | `auth.update_password(&form.password).await?` |
| Change password | `auth.update_password(&form.password).await?` (after `current_password` validation) |

To handle a failed login yourself, call `validate` before `login` — `validate` checks the
credentials and returns `Option<User>` without signing the user in, so you can log failures or
tell suspended users why they're locked out. Since 0.5.0 `Auth::validate` also works on routes
without a session (stateless `/api/*` login endpoints, routes authenticated by a `RequestGuard`)
whenever the application registers a session guard for the user type:

```rust
let Some(user) = auth.validate(&form.email, &form.password).await? else {
    tracing::info!(email = form.email, "failed login");

    invalid!(email => "These credentials do not match our records.");
};

if user.suspended_at.is_some() {
    invalid!(email => "This account has been suspended.");
}

auth.login(&user).remember(form.remember).await?;
```

`create!` hashes a plain password for you, so a sign-up handler passes `password: &form.password`
straight to `create!` and then calls `auth.login(&user)`. On PostgreSQL and SQLite text
comparisons are case-sensitive, so `#[transform(lowercase)]` normalizes the email before
`unique(User::email)` and `attempt` run.

### Logging out

`logout` clears the session, regenerates the session ID and CSRF token, and invalidates the
user's remember-me cookies across all devices. With Inertia, turn on history encryption in your
Inertia middleware (`config.encrypt_history(true)`) and call `inertia.clear_history()` on logout,
so the back button can't restore pages the user saw while logged in:

```rust
pub async fn logout(auth: Auth<User>, inertia: Inertia) -> laravel::Result<Redirect> {
    auth.logout().await?;

    inertia.clear_history();

    Ok(Redirect::to("/"))
}
```

### Logging out the current device

`logout_current_device` does everything `logout` does for this browser (clears the session,
regenerates the session ID and CSRF token, removes this browser's remember-me cookie) but leaves
the user's remember-me cookies on their other devices working:

```rust
auth.logout_current_device().await?;
```

### Logging out other devices

```rust
#[laravel::input]
#[validate(authenticated)]
pub struct LogoutOtherDevices {
    #[validate(required, current_password)]
    password: Password,
}

pub async fn logout_other_devices(
    auth: Auth<User>,
    Valid(form): Valid<LogoutOtherDevices>,
) -> laravel::Result<Redirect> {
    auth.update_password(&form.password).await?;

    Ok(Redirect::back().with("status", "You're logged out on your other devices."))
}
```

Laravel stores a signed fingerprint of the password hash in each session and remember-me cookie
and verifies it on every request. Because Bcrypt salts every hash, `update_password` produces a
different stored hash even for the same password: the current device's fingerprint is refreshed
(so it stays signed in), and every other device fails the check on its next request and is logged
out. This happens whenever the stored hash changes, even if you write it another way — so raising
`BCRYPT_ROUNDS` logs each user out of their other devices once.

## Reading the current user

| Argument / call | Behaviour |
|---|---|
| `Authenticated<User>` | The user; redirects guests to the login page, or `401` for JSON requests |
| `Option<Authenticated<User>>` | `Some(user)` or `None` for guests (0.4.0) |
| `auth.user().await?` | `Option<User>`, for pages guests also see |
| `auth.check().await?` | `bool` |
| `auth.id().await?` | `Option<Id>` |
| `request.user().await?` | `Option<User>` — needs a type annotation |
| `request.authenticated().await?` | `bool`, without loading the model |

`Authenticated<User>` dereferences directly to your model, so `user.name` works. `Auth<User>` works
anywhere extractors are supported, including middleware. Laravel caches the resolved user for the
request, so `Auth`, `Authenticated`, `request.user()`, and `request.authenticated()` share one
lookup. Inside your Inertia middleware's `share`, where you only have `&Request`:

```rust
let user: Option<User> = request.user().await?;
```

## Protecting routes

```rust
use laravel::auth::{Authenticate, RedirectIfAuthenticated};

route.middleware(Authenticate).group(|route| {
    route.get("/dashboard", dashboard::show);
});

route.middleware(RedirectIfAuthenticated).group(|route| {
    route.get("/login", auth::show_login);
    route.post("/login", auth::login);
});
```

`Authenticate` sends a guest to the login page and, for a `GET` visit, stores that URL in the
session so `Redirect::intended` can return them there after logging in. A request expecting JSON,
or an application with no login page, receives `401` instead. `RedirectIfAuthenticated` sends
logged-in users to the `home` page, or else to `/`.

## Stateless authentication (session vs token guards)

The session guard uses the session cookie and works on `web` routes. For bearer tokens, API keys,
or signed credentials, implement `RequestGuard` on a service — its `user` method inspects the
`Request` and returns the user, or `None`:

```rust
use laravel::auth::RequestGuard;
use laravel::container::singleton;
use laravel::prelude::*;
use sha2::{Digest, Sha256};

#[singleton]
pub struct ApiTokens;

impl RequestGuard for ApiTokens {
    type User = User;

    async fn user(&self, request: &mut Request) -> laravel::Result<Option<User>> {
        let Some(token) = request.bearer_token() else {
            return Ok(None);
        };

        let hash = hex::encode(Sha256::digest(token));

        User::first_where(User::api_token.eq(hash)).await
    }
}

route.middleware(Authenticate::via::<ApiTokens>()).group(|route| {
    route.get("/me", users::me);
});
```

The example hashes the bearer token into an `api_token` column (`cargo add sha2 hex`) — store a
hash of each token, never the plaintext, so a database leak doesn't expose live credentials.

If the guard returns `Ok(None)`, Laravel tries any fallback guards; by default guests then get
`401` for JSON requests or a redirect to the login page. To send a bearer challenge instead,
return `Err(laravel::abort(401).with_header("WWW-Authenticate", "Bearer"))` — an error stops
authentication even if the route allows guests or has another guard. A guard that loads token
scopes can share them with the handler via `request.extensions_mut().insert(scopes)` before
returning `Ok(Some(user))` (only after authenticating the user, since a fallback guard may
authenticate someone else). Once the guard authenticates the request, `Authenticated<User>`,
`Auth<User>`, and `request.user()` resolve to that user. A request guard needs no session, so it
works on `api` routes — but there, `login`, `attempt`, `logout`, `logout_current_device`, and
`update_password` return a server error.

### Fallback guards and optional authentication (0.4.0)

Chain `.or::<G>()` to try several request guards in order, `.or_session()` to fall back to the
session guard (needs a session; on `web` routes `PreventRequestForgery` runs before route
middleware, so token clients on state-changing requests need CSRF handling or a stateless `api`
route), and `.optional()` to allow guests through on a public route:

```rust
route.get("/items", items::index)
    .middleware(Authenticate::via::<ApiTokens>().or::<DeviceTokens>());

route.get("/me", users::me)
    .middleware(Authenticate::via::<ApiTokens>().or_session());

route.get("/posts", posts::index)
    .middleware(Authenticate::via::<ApiTokens>().optional());

route.get("/feed", feed::index)
    .middleware(Authenticate::via::<ApiTokens>().or_session().optional());
```

With `.optional()`, extract `Option<Authenticated<User>>` (or call `auth.user().await?`) to
accept guests; without `.or_session()`, `.optional()` ignores session cookies even on `web`.

## Authorization

```rust
use laravel::auth::policy;

pub struct PostPolicy;

#[policy]
impl PostPolicy {
    pub fn update(user: &User, post: &Post) -> bool {
        Self::owns(user, post)
    }

    pub fn delete(user: &User, post: &Post) -> bool {
        Self::owns(user, post)
    }
}

impl PostPolicy {
    fn owns(user: &User, post: &Post) -> bool {
        user.id == post.user_id
    }
}
```

Each method takes the user first, then the model if applicable. `#[policy]` treats **every**
function in the block as an ability, so shared helpers like `owns` go in a separate `impl` block
without the attribute. The usual ability names are `view_any`, `view`, `create`, `update`,
`delete`, `restore`, and `force_delete`, but you may add any ability you need. Policies live in
`src/policies/` (re-exported from `src/policies/mod.rs`) or alongside the model in
`src/models/post.rs` (re-exported from `src/models/mod.rs`).

| Return type | Meaning |
|---|---|
| `bool` | Allow / deny |
| `Access::allow()` | Allow |
| `Access::deny("message")` | Deny with a message |
| `Access::deny_as_not_found()` | Deny as a `404` |
| `Access::deny_with_status(401)` | Deny with a specific status |
| `laravel::Result<Access>` | Async check |

`false` denies with `403` and "This action is unauthorized." Abilities without a record take only
the user: `pub fn create(user: &User) -> bool`. Abilities that involve no model at all (viewing an
admin dashboard) go in their own policy. Guests: a method accepting `&User` denies guests without
running; accept `Option<&User>` to evaluate them. An async method that returns `Err` (a failed
query) fails the request with `500` rather than counting as a denial.

Administrators:

```rust
fn before(user: &User) -> Option<bool> {
    user.is_admin.then_some(true)
}

// or, per ability:
fn before(user: &User, ability: &str) -> Option<bool> {
    if ability == "force_delete" { return None; }
    user.is_admin.then_some(true)
}
```

`before` runs before every other method: `Some(true)` grants immediately, `Some(false)` denies
immediately, `None` falls through to the ability. Because it takes `&User`, it is skipped for
guests, so `Option<&User>` methods can still evaluate them.

Checking:

```rust
user.authorize(PostPolicy::update, &post).await?;      // error → the configured status and message
let can = user.can(PostPolicy::delete, &post).await?;  // bool
user.authorize(PostPolicy::create, ()).await?;
user.authorize(PostPolicy::move_to, (&post, &category)).await?;  // up to 3 extra args, as a tuple
auth.authorize(PostPolicy::view, &post).await?;        // guests see the page
request.authorize(PostPolicy::create, ()).await?;
```

Both come from the `Authorizable` trait in the prelude, implemented automatically for every
`Authenticatable` model. Guests get `403` from `authorize` and `false` from `can` unless the policy
method accepts `Option<&User>`.

In a form, authorize before validating:

```rust
#[laravel::input]
#[validate(authorize(PostPolicy::update, route("post")))]
pub struct UpdatePost {
    #[validate(required, max_length(255))]
    title: String,
}
```

`route("post")` resolves the route parameter and passes the model to the policy; a user who may
not update the post gets the denial's response, not validation errors. When the parameter name
matches the model's snake_case name (`{post}` for `Post`) write just `route`:
`#[validate(authorize(PostPolicy::update, route))]`. For an ability without a record, leave the
arguments out: `#[validate(authorize(PostPolicy::create))]`. For several records, list them in
the method's parameter order, mixing inferred and explicit:
`authorize(PostPolicy::move_to, route, route("destination"))`.

For non-user actors, `impl Authorizable for Team {}` with an empty body, write the policy with the
type first (`pub fn create(team: &Team) -> bool`), then `team.authorize(ProjectPolicy::create, ())`.
Every method of a policy takes the same type first, so write one policy per type.

### Sharing abilities with the frontend

Check abilities on the server and pass the results to your views or Inertia pages, so a page can
hide an **Edit** button from someone who can't edit:

```rust
// Views: evaluate in the handler, pass through data!
let can = data! {
    update => user.can(PostPolicy::update, &post).await?,
    delete => user.can(PostPolicy::delete, &post).await?,
};

Ok(view("posts.show", data! { post, can }))
```

```html
{% if can.update %}
    <a href="/posts/{{ post.id }}/edit">Edit</a>
{% endif %}
```

With Inertia, pass them as props — `props! { "post" => &post, "can" => can }` where `can` is a
`json!({ "update": .., "delete": .. })`. For abilities every page needs, return them from your
Inertia middleware's `share` method:

```rust
impl inertia::Middleware for HandleInertiaRequests {
    async fn share(&self, request: &Request) -> laravel::Result<Props> {
        let user: Option<User> = request.user().await?;

        Ok(props! {
            auth => json!({
                "user": user,
                "permissions": {
                    "post": { "create": request.can(PostPolicy::create, ()).await? },
                },
            }),
        })
    }
}
```

For abilities every template needs, share them per request with `laravel::view::share` inside a
middleware.

### Testing authorization

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn only_the_author_may_update_a_post(app: Application) -> laravel::Result<()> {
    app.put(format!("/posts/{}", post.id))
        .acting_as(&other)
        .json(json!({ "title": "Goodbye" }))
        .await
        .assert_forbidden()
        .assert_json_path("message", "You do not own this post.");

    app.put(format!("/posts/{}", post.id))
        .acting_as(&author)
        .json(json!({ "title": "Goodbye" }))
        .await
        .assert_redirect();

    Ok(())
}
```

A policy method is an ordinary function, so a unit test may call it directly, for example
`PostPolicy::update(&user, &post)`. `before` runs in a direct call too.

## Sessions

```rust
pub async fn show(session: Session) -> String {
    let theme: Option<String> = session.get("theme");
    format!("You're using the {} theme", theme.as_deref().unwrap_or("light"))
}
```

`StartSession` is in the `web` group, so every route in `src/routes/web.rs` has a session; routes
in `src/routes/api.rs` are stateless. Taking `Session` on a route that doesn't run `StartSession`
fails the request with a server error — if your handler already takes `Request`, or the route
might not have a session, call `request.session()`, which returns `laravel::Result<&Session>`.

| Call | Does |
|---|---|
| `session.get::<T>("key")` | `Option<T>`; dot paths reach nested values (`"settings.theme"`) |
| `session.put("key", value)` | Store any `Serialize` value; creates nested objects |
| `session.has("key")` / `exists("key")` | Present and not `null` / present even if `null` |
| `session.pull::<T>("key")` | Read and remove |
| `session.all()` | Everything, as a JSON map |
| `session.flash("status", "..")` | Available for this request and the next only |
| `session.reflash()` / `keep([..])` | Extend all flashed data / only these keys |
| `session.now("status", "..")` | Available in this request only |
| `session.forget("key")` / `flush()` | Remove one / everything (keeps the CSRF token) |
| `session.regenerate()?` | New ID + CSRF token, data preserved (on login) |
| `session.invalidate()?` | Destroy and regenerate (on logout) |
| `session.token()` | The CSRF token |
| `session.previous_url()` | The last page the user visited (`Some(..)` when there is one) |

`get` returns `None` when the key is missing or the stored value doesn't match the requested type.
The session is saved after the handler returns, before the body is sent — with a streamed
response, make changes before returning the stream.

`regenerate` and `invalidate` both issue a new CSRF token. With a server-side driver the old
session ID stops working immediately; the `cookie` driver keeps no server state, so a copy of an
old session cookie stays valid until it expires — use a server-side driver when logout must revoke
the session everywhere.

### Configuration

`SESSION_DRIVER` selects the store. New applications use `database`, which every server shares
and which survives deploys; `cookie` is the default when `SESSION_DRIVER` isn't set. Built-in
drivers: `database`, `redis`, `file` (`storage/framework/sessions`), `cookie`, `memory` (cleared
on restart, ideal for tests).

Sessions expire after `SESSION_LIFETIME` minutes of inactivity (**120** by default). The `cookie`
driver always encrypts its data; set `SESSION_ENCRYPT=true` to encrypt the others.

| Variable | Sets | Default |
|---|---|---|
| `SESSION_COOKIE` | The cookie's name | the app's name, as `my_app_session` |
| `SESSION_DOMAIN` | The cookie's `Domain` | none |
| `SESSION_SECURE_COOKIE` | Whether the cookie is sent only over HTTPS | when `APP_URL` is `https` |
| `SESSION_SAME_SITE` | The cookie's `SameSite` | `lax` |
| `SESSION_EXPIRE_ON_CLOSE` | Whether the session ends when the browser closes | `false` |
| `SESSION_CONNECTION` | The database or Redis connection | your default connection |
| `SESSION_TABLE` | The `sessions` table name | `sessions` |

The `cookie` driver works while sessions stay small: browsers ignore cookies larger than 4 KB, and
that limit includes flashed old input and validation errors, so one long text field can overflow
it. In debug mode and in tests, an oversized session fails the request.

### The database session table

`laravel::session::table!()` in a migration creates the table. Each row records the user's ID, IP
address, and user agent from the session's most recent request, so you can list active devices.
Expired rows are deleted automatically on 2 out of every 100 requests using a lottery — customize
it with the `lottery` field in `src/config/session.rs` (`Lottery::odds(1, 50)`).

Redis sessions need the `redis` Cargo feature and `SESSION_DRIVER=redis`; they use your default
Redis connection (or `SESSION_CONNECTION`) and a separate Redis database from your cache, so
clearing the cache doesn't sign users out.

### Session stores of your own

Implement `SessionStore` (`read`, `write`, `destroy`, plus optional `collect_garbage` and
`destroy_others`) and register it — the factory receives the container:

```rust
app.sessions().extend("memcached", |_app| async { Ok(MemcachedStore {}) });
```

Laravel serializes and encrypts the payload for you, so the store saves and returns it unchanged.
When `write` is `Write::Existing`, update only if the session still exists, so a session destroyed
by a concurrent logout stays destroyed.

### Testing sessions

Tests use the `memory` driver by default. Seed a request with `with_session`, then assert what the
request left behind (including flash data) with `assert_session_has` and `assert_session_missing`;
`assert_session_present` verifies only that a key exists:

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn placing_an_order_uses_the_coupon(app: Application) {
    app.post("/orders")
        .with_session(json!({ "coupon": "WELCOME10" }))
        .await
        .assert_session_has("status", "Order placed!")
        .assert_session_missing("coupon");
}
```

## Cookies

Cookies on `web` routes are encrypted and signed automatically; routes outside the `web` group
send them unencrypted. For data that should stay on your server, use the session instead.

```rust
let theme = request.cookie("theme").unwrap_or_else(|| "light".to_owned());
```

`cookie` returns `Option<String>`, or `None` when the browser didn't send it or the value failed
to decrypt because the client modified it. Every response type supports `with_cookie`, including
redirects, views, and `Json`; attaching a cookie replaces any cookie with the same name, path, and
domain. Middleware may attach cookies to the response from `next.run(request)` too.

### Cookie attributes

A `(name, value)` tuple creates a session-scoped cookie that lasts until the browser closes. For a
lifetime or custom attributes, build a `Cookie`:

```rust
use laravel::cookie::{Cookie, SameSite};

Response::new("Saved")
    .with_cookie(Cookie::new("theme", "dark").max_age(30.days()))
    .with_cookie(Cookie::new("cookie_consent", "accepted").forever())
    .with_cookie(Cookie::new("embed", "1").same_site(SameSite::None).secure(true))
```

| Method | Attribute | Effect |
|---|---|---|
| `max_age(span)` | `Max-Age` | Keeps the cookie for this long. |
| `expires(time)` | `Expires` | Keeps the cookie until a time, such as `laravel::now().end_of_day()?`. |
| `forever()` | `Max-Age` | Keeps the cookie for 400 days, the longest browsers allow. |
| `path(path)`, `domain(domain)` | `Path`, `Domain` | Where the browser sends the cookie. |
| `secure(bool)` | `Secure` | Sends the cookie only over HTTPS. |
| `http_only(bool)` | `HttpOnly` | Hides the cookie from JavaScript. Pass `false` to let scripts read it. |
| `same_site(SameSite)` | `SameSite` | Whether the browser sends it with cross-site requests: `Lax`, `Strict`, or `None`. |

New cookies inherit `Path`, `Domain`, `Secure`, and `SameSite` from your session configuration and
have `HttpOnly` enabled unless you override them — safe defaults, so you usually only set a
lifetime.

### Deleting cookies

`without_cookie` sends an expired cookie so the browser deletes it. If the cookie was set with a
custom path or domain, the removal must specify the same ones:

```rust
Response::new("Dismissed").without_cookie("tour")

Response::new("Dismissed").without_cookie(Cookie::new("tour", "").path("/admin"))
```

### Excluding cookies from encryption

`EncryptCookies` runs first in the `web` group. To let JavaScript or another application read a
cookie, replace the middleware with one that skips it, and disable `HttpOnly` when you attach it:

```rust
use laravel::cookie::EncryptCookies;

.with_middleware(|middleware, _| {
    middleware.replace(EncryptCookies::except(["theme"]));
})

Response::new("Saved").with_cookie(Cookie::new("theme", "dark").http_only(false))
```

> [!WARNING]
> `EncryptCookies` encrypts only cookies on responses that pass back through it — a global
> middleware's cookies go out unencrypted. And only exclude cookies with no sensitive data:
> visitors can read and modify them.

### Testing cookies

Send an incoming cookie with `cookie`, and assert outgoing cookies with `assert_cookie` and
`assert_cookie_expired`. Both work with plain values, so you never encrypt or decrypt by hand:

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn the_theme_can_be_changed(app: Application) {
    app.get("/").cookie("theme", "dark").await.assert_see("Your theme is dark");

    app.post("/theme").await.assert_cookie("theme", "dark");

    app.post("/tour/dismiss").await.assert_cookie_expired("tour");
}
```

`with_cookies_from(&response)` carries a response's cookies (including the session cookie) into
the next request.

## CSRF

The `web` group's `PreventRequestForgery` checks every request except `GET`, `HEAD`, and
`OPTIONS` — so make sure those three never change data. It checks in two steps:

1. If `Sec-Fetch-Site` says the request comes from your own origin, it passes. Modern browsers
   send that header over HTTPS, covering nearly every request from your own pages.
2. Otherwise the request must carry the CSRF token stored in the session. Missing or mismatched,
   it is rejected with `403` and `X-CSRF-Error: token-mismatch`.

Laravel changes the token on login and logout.

Older browsers don't send `Sec-Fetch-Site`, and no browser sends it over plain HTTP, so send the
token from all forms and JavaScript requests. A form uses a hidden `_token` field that
`csrf_field()` renders:

```html
<form method="POST" action="/profile">
    {{ csrf_field() }}
</form>
```

On every `web` response the middleware puts the token in an `XSRF-TOKEN` cookie; Axios and the
Inertia client read it and send `X-XSRF-TOKEN` automatically. Clients that don't read cookies
(like `fetch`) send `X-CSRF-TOKEN` instead, read from a meta tag rendered with `csrf_token()` —
and read it on every request, not once at load, because the token changes when the user logs in:

```html
<meta name="csrf-token" content="{{ csrf_token() }}">
```

```js
fetch("/messages", {
    method: "POST",
    headers: {
        "Content-Type": "application/json",
        "X-CSRF-TOKEN": document.querySelector('meta[name="csrf-token"]').content,
    },
    body: JSON.stringify({ body: "Hello!" }),
});
```

### Excluding URIs from protection

A webhook has no way of knowing your user's token, so verify those requests with the provider's
signature instead. A webhook rarely needs the session, so the best place is usually
`src/routes/api.rs`, which CSRF protection doesn't cover. To keep one in `src/routes/web.rs`,
exclude it:

```rust
use laravel::http::middleware::PreventRequestForgery;

route.post("/stripe/webhook", webhooks::stripe)
    .without_middleware::<PreventRequestForgery>();
```

For several URIs at once, replace the middleware with one listing the URIs to skip — `*` matches
any part of a URI, so `stripe/*` excludes everything under `/stripe`:

```rust
.with_middleware(|middleware, _| {
    middleware.replace(
        PreventRequestForgery::new().except(["stripe/*", "webhooks/*"]),
    );
})
```

### Accepting requests from subdomains

A page on `dashboard.example.com` posting to `example.com` is same-**site** but not same-origin,
so the middleware checks it for a token. To let your other subdomains through without one, call
`allow_same_site`:

```rust
.with_middleware(|middleware, _| {
    middleware.replace(PreventRequestForgery::new().allow_same_site());
})
```

With Inertia you may send users back to their form with a message instead of showing the `403`
page — register a renderer for `TokenMismatch`.

## Hashing

```rust
let hash = laravel::hash::make("correct horse battery staple").await?;
assert!(laravel::hash::check("correct horse battery staple", &hash).await);
```

Bcrypt cost comes from `BCRYPT_ROUNDS` (**12** by default; each increment doubles the hashing
time). `create!`/`update!` hash a plain password assigned to a `PasswordHash` column
automatically, so `hash::make` is only needed outside a model write. `hash::check` returns `false`
for a mismatch or a malformed hash. Tests using `for_testing` hash with fewer rounds to stay fast.

`PasswordHash` is bound and read as text by queries and prints as `PasswordHash([redacted])`; it
doesn't implement `Serialize`, so a `Serialize` struct must `#[serde(skip)]` the field or it won't
compile. Use `hash::needs_rehash` right after a successful `check` to know when to upgrade a
stored hash while you still have the plain text — `attempt` does this for you.

### Bootstrapping an admin account in a deployed app

There is no built-in command to create a user, so a fresh deployment's first admin is inserted
straight into `users` with a bcrypt hash `hash::check` accepts:

- Generate the hash with the app's cost (`BCRYPT_ROUNDS`, 12 by default):
  `mkpasswd -m bcrypt -R 12 'password'`. `$2b$` hashes verify fine — `check` accepts `$2a$`,
  `$2b$`, and `$2y$`.
- Insert with `email_verified_at = now()`, `is_admin = true`, and a lowercase `username` that
  passes the app's username rule (the email's local part works). Run the SQL through the same
  env wrapper the unit uses, with the SQL on **stdin** — `runuser -u app -- psql "$DATABASE_URL"`
  cannot read a `0600` file in `/tmp` owned by root:

  ```bash
  printf '%s\n' "INSERT INTO users (...) VALUES (...)" | \
    ssh host 'cd /opt/app/current && runuser -u app -- bws-exec app psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At'
  ```

- Verify with a real login, not by reading the row: `GET /login` for the `XSRF-TOKEN` cookie
  (URL-decode its value), `POST /login` with `email`, `password` and header
  `X-XSRF-TOKEN: <decoded>`, expect `302` to the dashboard and `200` on the admin page.
- Remove throwaway accounts created while testing the deployment together with their
  `personal_access_tokens` and `sessions` rows — an admin check only proves the session works.

## Encryption

`laravel::crypt` encrypts with AES-256 and signs each value with a MAC, so a changed value fails
to decrypt. Laravel also uses the encrypter for your cookies, including the session cookie.

- `APP_KEY` holds the key; `laravel key:generate` creates `.env` from `.env.example` with a secure
  random key, and refuses to replace a key that's already set unless you pass `--force`.
- `APP_CIPHER` selects the cipher: `AES-256-CBC` by default, or `AES-128-CBC`, `AES-128-GCM`,
  `AES-256-GCM`. Configure it **before** generating `APP_KEY` (AES-128 needs a shorter key), and
  note that changing it later makes existing ciphertext unreadable, even with old keys listed.
- `crypt::encrypt_string` / `decrypt_string` for strings; `encrypt` / `decrypt` for any
  `Serialize` value as JSON (name the type when decrypting: `let token: social::Token =
  crypt::decrypt(encrypted)?`).
- `Encrypted<T>` marks a model column encrypted at rest; it derefs to the inner value, redacts
  `Debug` as `Encrypted([redacted])`, and doesn't implement `Serialize`, so `#[serde(skip)]` is
  required. Give the column a `text` type, since ciphertext is longer and varies in length.
  `Encrypted<Vec<T>>`, `Encrypted<HashMap<K, V>>`, `Encrypted<serde_json::Value>`, and a struct
  deriving `db::Json` all work.
- `Encrypter::new([7; 32], Cipher::Aes256Cbc)?` builds an explicit-key encrypter (AES-CBC with
  HMAC-SHA256, or GCM).

### Key rotation

Changing `APP_KEY` makes every encrypted cookie unreadable, including the session cookie, so all
users are logged out. List old keys in `APP_PREVIOUS_KEYS`, comma-separated, exactly as they were
in `APP_KEY`:

```ini
APP_KEY="base64:J63qRTDLub5NuZvP+kb8YIorGS6qFYHKVo6u7179stY="
APP_PREVIOUS_KEYS="base64:2nLsGFGzyoae2ax3EF2Lyq/hH6QghBGLIq5uL+Gp8/w="
```

Laravel always encrypts with the current key and decrypts by trying the current key, then each
previous key — so users stay logged in and already-sent signed URLs and reset links keep working.
To rotate: copy the current `APP_KEY` into `APP_PREVIOUS_KEYS`, then `laravel key:generate --force`.

Database values stay encrypted under the old key until rewritten; assigning the column in an
update re-encrypts it with the current key, while leaving it unchanged skips the write. Check
`uses_previous_key()` to find rows that still need re-encryption before dropping the old key, and
iterate large tables with `lazy_by_id` rather than loading every row:

```rust
use laravel::console::{Console, command};
use laravel::model::update;
use laravel::stream::TryStreamExt;

/// Encrypt every user's GitHub token with the current key.
#[command("users:reencrypt-tokens")]
pub async fn reencrypt_tokens(console: &mut Console) -> laravel::Result<()> {
    let mut users = User::query().filter(!User::github_token.is_null()).lazy_by_id(100);

    while let Some(mut user) = users.try_next().await? {
        let Some(token) = user.github_token.clone() else {
            continue;
        };

        if token.uses_previous_key() {
            update!(user { github_token: token.into_inner() }).await?;
        }
    }

    console.success("Tokens re-encrypted.");

    Ok(())
}
```

`into_inner()` unwraps the plaintext so the update re-encrypts it with the current key. A loaded
model decrypts with the current key then each previous key; when no key works, the query fails
with an error naming the column. `is_null()` still works on `Option<Encrypted<..>>` columns, but
value comparisons don't compile.

## Email verification

Derive `MustVerifyEmail` on `User` (it reads `email` and `email_verified_at`) and implement
`From<&User> for Address` so the user is a mail recipient. Then add three routes behind
`Authenticate` — the notice page, the resend route, and the link handler — throttled in separate
buckets so a user who requests a new link can open it immediately:

```rust
use laravel::auth::Authenticate;
use laravel::http::middleware::Throttle;

route.middleware(Authenticate).group(|route| {
    route.get("/verify-email", verification::notice);

    route
        .post("/verify-email", verification::resend)
        .middleware(Throttle::per_minute(6).bucket("verification-resend"));

    route
        .get("/verify-email/{id}/{hash}", verification::verify)
        .middleware(Throttle::per_minute(6).bucket("verification-verify"));
});
```

Mark `notice` with `#[laravel::auth::page(verification_notice)]` and `verify` with
`#[laravel::auth::page(verify_email)]`.

### Sending links

`EmailVerification<User>` as a handler argument; `send_link(&user)` queues a `VerificationEmail`
with a signed link valid for **60 minutes**, and does nothing if the email is already verified.
Send the first link right after sign-up:

```rust
pub async fn sign_up(
    auth: Auth<User>,
    verification: EmailVerification<User>,
    Valid(form): Valid<SignUp>,
) -> laravel::Result<Redirect> {
    let user = create!(User { .. }).await?;

    auth.login(&user).await?;
    verification.send_link(&user).await?;

    Ok(redirect!(dashboard::show))
}
```

`verification.url(&user)?` builds the same link when you want to send a mailable of your own —
check `has_verified_email()` first, because your own mail goes out even to a verified user.

### Verifying

```rust
#[laravel::auth::page(verify_email)]
pub async fn verify(verification: EmailVerification<User>) -> laravel::Result<Redirect> {
    verification.verify().await?;

    Ok(Redirect::intended(dashboard::show, ()).with("status", "Your email is verified."))
}
```

`verify` checks the link wasn't changed or expired and that it was sent to the logged-in user at
their current address, then sets `email_verified_at` and returns the user. A repeated visit gives
the same result. It rejects: guests (redirected to login, then `Redirect::intended` brings them
back), expired or tampered links (`403` with `InvalidSignature`), and links belonging to another
user or an outdated address (`403` with `InvalidVerificationLink`). Catch those two inside the
handler with `error.is::<..>()` to redirect to the notice page with a status instead, or register a
global renderer.

When the user type is generic (e.g. inside a package), call `auth::has_verified_email(&user)`,
which also returns `true` for a user whose type doesn't derive `MustVerifyEmail`.

`RequireVerifiedEmail` lets only verified users through; put it after `Authenticate`:

```rust
route.middleware(Authenticate).middleware(RequireVerifiedEmail).group(|route| {
    route.get("/billing", billing::show);
});
```

It redirects unverified users to your notice page (`403` for JSON requests), and
`Redirect::intended` in your `verify` handler returns them to the page they wanted. If `User`
doesn't derive `MustVerifyEmail`, it allows every logged-in user through. Check directly with
`user.has_verified_email()`.

### Changing the email

Clear `email_verified_at` in the same update and send a new link, so the account can't keep a
verified badge on an address nobody proved:

```rust
#[laravel::input]
#[validate(authenticated)]
pub struct UpdateEmail {
    #[transform(lowercase)]
    #[validate(required, email)]
    email: String,
}

pub async fn update_email(
    Authenticated(mut user): Authenticated<User>,
    verification: EmailVerification<User>,
    Valid(form): Valid<UpdateEmail>,
) -> laravel::Result<Redirect> {
    update!(user { email: &form.email, email_verified_at: None }).await?;

    verification.send_link(&user).await?;

    Ok(Redirect::back())
}
```

Any link sent to the previous address becomes invalid immediately, because each link is hashed
against the user's current email.

### Testing verification

Fake mail, read the signed `url` from the queued `VerificationEmail`, and visit it as the user.
The default `User` factory creates verified users; use `.unverified()` for unverified ones:

```rust
use laravel::auth::VerificationEmail;
use laravel::mail;
use laravel::testing::prelude::*;

#[laravel::test]
async fn users_can_verify_their_email(app: Application) -> laravel::Result<()> {
    let mail = mail::fake();
    let user = User::factory().unverified().create().await?;

    app.post("/verify-email").acting_as(&user).await.assert_redirect();

    let emails = mail.queued::<VerificationEmail>();
    let link = &emails[0].mailable().url;

    app.get(link)
        .acting_as(&user)
        .await
        .assert_redirect_to(route!(dashboard::show)?);

    Ok(())
}
```

## Password reset

`Passwords<User>` generates and verifies reset tokens, sends the email, and updates the password,
while your application owns the routes and forms. Configure authentication first, implement
`From<&User> for Address` for the recipient, and note that reset emails are **queued**, so a queue
worker must be running. Tokens live in your default cache store — use `database` or `redis` when
you run more than one server.

### Routing

A reset needs four routes: two for the forgot-password form and the link, two for the reset form
and the save. Put them in `web`, behind `RedirectIfAuthenticated`:

```rust
route.middleware(RedirectIfAuthenticated).group(|route| {
    route.get("/forgot-password", passwords::show_forgot_password);
    route.post("/forgot-password", passwords::send_reset_link);
    route.get("/reset-password/{token}", passwords::show_reset_password);
    route.post("/reset-password", passwords::reset_password);
});
```

### Sending reset links

```rust
use laravel::auth::Passwords;

pub async fn send_reset_link(
    passwords: Passwords<User>,
    Valid(form): Valid<ForgotPassword>,
) -> laravel::Result<Redirect> {
    passwords.send_reset_link(&form.email).await?;

    Ok(
        Redirect::back()
            .with("status", "If that email has an account, we've sent it a reset link."),
    )
}
```

When no user matches, `send_reset_link` sends nothing and returns the same outcome, so the
response never reveals whether an account exists — keep your status message identical in both
cases. A second request within **60 seconds** is skipped; otherwise the new link replaces the
previous one.

### Resetting the password

The email link opens the handler marked `#[laravel::auth::page(reset_password)]`. The token
arrives in the `{token}` route parameter and the email in the query string
(`https://acme.test/reset-password/4Fq…?email=taylor%40laravel.com`), so read it with `Params` and
a `#[laravel::query]` struct. Make the email field read-only with `autocomplete="username"` so a
password manager saves the new password for that account.

```rust
passwords.reset(&form.email, &form.token, &form.password).await?;
```

`reset` verifies the token, stores the new password, and returns the user. Each token is
single-use and valid for **60 minutes**; an invalid or expired token returns a validation error on
the `email` field with "This password reset token is invalid." Like changing a password, a reset
logs the user out on every device. It doesn't log them in — pass the returned user to
`auth.login(&user)` if you want that.

To catch an expired or already-used link before the user types a password, call `validate` on the
reset page: it returns the matching user or `None` **without consuming the token**.

### Sending with a custom mailable

`send_reset_link_with` generates a token and hands you the user and token, so you can build the
link and queue your own mailable. A token is bound to the email it was generated for, so put that
same address in the link:

```rust
passwords
    .send_reset_link_with(&form.email, async |user, token| {
        let url = route!(show_reset_password, token = &token, email = &form.email)?;

        mail::to(&user).queue(ResetYourPassword { name: user.name.clone(), url }).await
    })
    .await?;
```

Because a reset token can change a password, keep it out of unencrypted storage: queue via
`mail::to(..).queue(..)`, which encrypts queued mail, rather than putting the token in a plain
queued job. To restyle the built-in email without writing a mailable, copy
`resources/views/auth/reset-password.html` to
`resources/views/vendor/laravel/auth/reset-password.html`; the template receives `url` and
`minutes`.

### Testing resets

Fake mail, read the `token` from the queued `ResetPasswordEmail`, and submit the reset form with
it:

```rust
use laravel::auth::ResetPasswordEmail;
use laravel::mail;
use laravel::testing::prelude::*;

#[laravel::test]
async fn users_can_reset_their_password(app: Application) -> laravel::Result<()> {
    let mail = mail::fake();
    let user = User::factory().create().await?;

    app.post("/forgot-password")
        .form([("email", user.email.as_str())])
        .await
        .assert_redirect();

    let emails = mail.queued::<ResetPasswordEmail>();
    let token = &emails[0].mailable().token;

    app.post("/reset-password")
        .form([
            ("token", token.as_str()),
            ("email", user.email.as_str()),
            ("password", "new-password"),
            ("password_confirmation", "new-password"),
        ])
        .await
        .assert_redirect_to(route!(auth::show_login)?);

    Ok(())
}
```

## Authentication events (0.4.0)

`laravel::auth::events` provides `Registered<U>`, `LoginThrottled`, `AttemptingLogin`,
`CredentialsValidated<U>`, `LoginFailed<U>`, `LoggedIn<U>`, `UserAuthenticated<U>`,
`LoggedOut<U>`, `CurrentDeviceLoggedOut<U>`, `OtherDevicesLoggedOut<U>`,
`PasswordResetLinkSent<U>`, `PasswordReset<U>`, and `EmailVerified<U>`. Listen with a normal
`#[listener]` (e.g. update `last_login_at` on `LoggedIn<User>`). Since 0.5.0 `LoggedIn.remember`
is `true` both when a user logs in with "remember me" enabled and when their remember cookie logs
them back in — check `auth.via_remember()` on the request to tell the two apart; `AttemptingLogin`, `LoginFailed`, and `LoginThrottled` carry
`event.login` (never the password); `LoginFailed.user` holds the matching user or `None`. Your
sign-up handler dispatches `Registered { user }` itself with `laravel::event::dispatch(..).await?`
after creating the user and before `login`. Request guards and `acting_as` in tests do not fire
login events. Listener errors are reported without interrupting authentication.

## Social login

`laravel::auth::social` handles the OAuth redirect, state verification, and profile lookup,
returning the provider ID, name, and email so your application can store what it needs and sign
the user in with `Auth`. Because social login stores OAuth state in the session, register its
routes in the `web` group.

### Configuration

Add only the providers you offer, and register `/auth/{provider}/callback` as the callback URL
(for example `https://example.com/auth/google/callback`; for local development also
`http://localhost:8000/auth/google/callback`):

```ini
GOOGLE_CLIENT_ID=
GOOGLE_CLIENT_SECRET=

GITHUB_CLIENT_ID=
GITHUB_CLIENT_SECRET=

MICROSOFT_CLIENT_ID=
MICROSOFT_CLIENT_SECRET=
```

To use another callback URL, set `GOOGLE_REDIRECT_URI`, `GITHUB_REDIRECT_URI`, or
`MICROSOFT_REDIRECT_URI` and give your callback route the same path (a bare path is relative to
your application's URL). For GitHub Enterprise Server, set `GITHUB_URL`; Laravel sends users there
and reads their profile from its `/api/v3` API.

`MICROSOFT_TENANT` must match the app registration's supported account types:

| `MICROSOFT_TENANT` | Who can log in |
|---|---|
| `common` | Anyone with a work, school, or personal Microsoft account. The default |
| `organizations` | Anyone with a work or school account |
| `consumers` | Anyone with a personal Microsoft account |
| A tenant ID | Only people in that one organization |

Add the `xms_edov` optional claim to the Microsoft ID token under **Token configuration**: it
confirms a work or school account's email is verified by Microsoft, and without it Laravel treats
those addresses as unverified and won't link the accounts to existing users. Personal accounts
don't need it.

### Preparing the users table

Add `provider` and `provider_id` columns, a unique index over both, and make `password` nullable
for users who sign up without one. On the model, `password` becomes `Option<PasswordHash>` and
`provider` is `Option<Provider>` (storing `google`, `github`, …). The login form keeps working for
users who have a password; a provider-only user must set one via a password reset.

### Routing

Two routes — one sending the user to the provider, one receiving them back — with a `{provider}`
parameter, in `src/routes/web.rs` behind `RedirectIfAuthenticated`:

```rust
route.middleware(RedirectIfAuthenticated).group(|route| {
    route.get("/auth/{provider}/redirect", social::redirect);
    route.get("/auth/{provider}/callback", social::callback);
});
```

```rust
pub async fn redirect(Params(provider): Params<Provider>) -> laravel::Result<Redirect> {
    social::redirect(provider)
}
```

`social::redirect` accepts `google`, `github`, `microsoft`, and the names of providers you add. Any
other name is a `404`, and a provider whose client ID and secret aren't configured is also a `404`
while logging a warning naming the missing environment variables. For an Inertia `<Link>` visit it
forces a full page load, since a background request can't follow the redirect to the provider.

### Scopes and extra parameters

Each provider asks for the profile and email by default; `scopes` adds to the defaults, and
`with` passes other parameters. Social login sets `state`, `scope`, `redirect_uri`, and a few
others itself, and `with` **panics** if you pass one of them:

```rust
social::provider(Provider::GITHUB).scopes(["repo"]).redirect()

social::provider(Provider::GOOGLE).with([("prompt", "select_account")]).redirect()
```

### Dynamic client credentials (0.4.0)

To load OAuth credentials at runtime (for example per-tenant clients stored in the database),
pass a `laravel::config::social::Credentials` to `.client(..)` on both the redirect and the
callback. Laravel then ignores the provider's environment variables:

```rust
use laravel::auth::social::{self, Provider};
use laravel::config::social::Credentials;

let credentials = Credentials {
    client_id: team.google_client_id.clone(),
    client_secret: team.google_client_secret.clone(),
    redirect: Some(format!("/auth/google/callback?team={}", team.id)),
};

social::provider(Provider::GOOGLE).client(credentials).redirect();
// callback:
let profile = social::provider(Provider::GOOGLE).client(credentials).user().await?;
```

Every callback URL you supply must be registered with the OAuth provider.

### Logging the user in

`social::user(provider)` verifies the callback state against the session's login attempt and
fetches the profile. Always look a returning user up by `profile.provider` **and** `profile.id`
first — the provider ID stays the same when the user changes their email there — and never by
email alone:

```rust
pub async fn callback(
    Params(provider): Params<Provider>,
    auth: Auth<User>,
) -> laravel::Result<Redirect> {
    let profile = social::user(provider).await?;

    let Some(user) = find_or_create_user(&profile).await? else {
        return Ok(
            redirect!(login::show)
                .with("status", "We couldn't confirm your email address."),
        );
    };

    auth.login(&user).remember(true).await?;

    Ok(Redirect::intended(dashboard::show, ()))
}

async fn find_or_create_user(profile: &social::User) -> laravel::Result<Option<User>> {
    let linked = User::first_where(
        User::provider.eq(&profile.provider) & User::provider_id.eq(&profile.id),
    )
    .await?;

    if linked.is_some() {
        return Ok(linked);
    }

    let Some(email) = profile.verified_email() else {
        return Ok(None);
    };

    if let Some(mut user) = User::first_where(User::email.eq(email)).await? {
        if user.email_verified_at.is_none() {
            update!(user { password: None, email_verified_at: laravel::now() }).await?;
        }

        if user.provider.is_none() {
            update!(user { provider: &profile.provider, provider_id: &profile.id }).await?;
        }

        return Ok(Some(user));
    }

    let user = create!(User {
        name: profile.name.as_deref().unwrap_or(email),
        email,
        email_verified_at: laravel::now(),
        provider: &profile.provider,
        provider_id: &profile.id,
    })
    .await?;

    Ok(Some(user))
}
```

`find_or_create_user` is the whole linking policy in one place: match by provider ID, then by a
**verified** email (lowercase it first — the 0.4.0 guide maps `verified_email().map(str::to_lowercase)`
so PostgreSQL/SQLite exact comparisons match stored addresses), then create. The provider confirmed the address, so the new user is marked
verified and gets no verification email; when the provider sends no verified address, the user goes
back to the login page with a message.

### Linking existing accounts

Someone who signed up with a password may later click **Continue with Google**; the handler finds
their account by email, links it, and logs them in. Clearing the password before linking an
unverified account closes a real hole: without it, an attacker could register with someone else's
email and a chosen password, wait for the owner to sign in with Google, then sign in with that
password. Clearing it also invalidates all existing sessions and remember cookies. Because the
provider verified ownership, the address is marked verified; the user can set a password later via
a reset.

Only link by an address `verified_email()` returns — an unverified address could be anyone's (the
administrator of any Microsoft organization can assign one of their accounts your user's email).
For display or contact use, read `profile.email`, whose `verified` flag says whether the provider
confirmed it.

> [!WARNING]
> `verified_email` trusts the provider's `email_verified` claim. On a provider someone else
> administers, such as a customer's Okta organization, that administrator decides which addresses
> count as verified. Link accounts by email only through providers whose administrators you trust.

### When the user cancels

`social::Error::Denied` responds with `403` if propagated with `?`; match it to send the user back
to the login page instead:

```rust
let profile = match social::user(provider).await {
    Ok(profile) => profile,
    Err(social::Error::Denied) => return Ok(redirect!(login::show)),
    Err(error) => return Err(error.into()),
};
```

`Error::InvalidState` is a `403` when the callback state doesn't match a login started in this
session (for example reopening an old callback URL). `Error::Provider` is a `502` when the provider
returns an error or an untrusted response, and Laravel logs the details automatically.

### Retrieving user details

`social::user` returns a `social::User` with the provider's profile fields:

| Field | Type | Description |
|---|---|---|
| `provider` | `Provider` | The provider the user signed in with |
| `id` | `String` | The user's stable provider ID |
| `name` | `Option<String>` | The user's full name |
| `nickname` | `Option<String>` | The username, like their GitHub username (`None` for Google and Microsoft) |
| `email` | `Option<Email>` | The address (`email.address`) and whether the provider verified it (`email.verified`) |
| `avatar` | `Option<String>` | The avatar URL (`None` for Microsoft) |
| `token` | `Token` | The OAuth access token for calling the provider's API on the user's behalf |
| `raw` | `serde_json::Value` | Raw claims or profile payload returned by the provider |

`Token` holds `access` (`String`), `refresh` (`Option<String>`), `expires_at`
(`Option<Timestamp>`), and `scopes` (`Vec<String>`). Store it in an encrypted column and read
`token.access` to call the provider's API later:

```rust
#[serde(skip)]
pub github_token: Option<Encrypted<Token>>,
```

```rust
update!(user { github_token: profile.token }).await?;

if let Some(token) = &user.github_token {
    let repos = client::get("https://api.github.com/user/repos")
        .token(&token.access)
        .await?;
}
```

For anything else the provider sends, read `raw`: for Google and Microsoft it holds the ID token's
claims, for GitHub the response of `/user` (which includes the company):

```rust
let company = profile.raw["company"].as_str();
```

### Restricting logins to your organization

Set `MICROSOFT_TENANT` to your tenant ID and Microsoft refuses everyone else. Google needs a check
in your callback, right after `social::user`, because Workspace accounts carry their domain in the
`hd` claim and personal accounts don't:

```rust
laravel::abort_if(profile.provider == Provider::GOOGLE && profile.raw["hd"] != "example.com", 403)?;
```

You may also pass `("hd", "example.com")` to `with` so Google's chooser offers only your
organization's accounts — but keep the check, since anyone can remove the parameter from the URL.

### Adding providers

Implement `social::Driver` and register it under any name; once registered, `social::redirect`,
`social::user`, and `social::fake` accept that name alongside `google`, so the routes, callback
handler, and tests above work unchanged. Register `/auth/gitlab/callback` as the provider's
callback URL. Laravel handles OAuth state, PKCE, session verification, and token exchange for you.

A driver supplies `authorize_url`, `token_url`, `scopes`, and a `user` method that loads the
profile from the issued tokens:

```rust
// src/social.rs
use laravel::auth::social::{self, Driver, Profile, Tokens};

pub struct GitLab {
    pub url: String,
}

impl Driver for GitLab {
    fn authorize_url(&self) -> String {
        format!("{}/oauth/authorize", self.url)
    }

    fn token_url(&self) -> String {
        format!("{}/oauth/token", self.url)
    }

    fn scopes(&self) -> &[&str] {
        &["openid", "profile", "email"]
    }

    async fn user(&self, tokens: &Tokens<'_>) -> Result<Profile, social::Error> {
        tokens.user_info(format!("{}/oauth/userinfo", self.url)).await
    }
}
```

`tokens.user_info` fetches an OpenID Connect user info endpoint (GitLab, Okta, Keycloak, Auth0)
and maps `sub` to `id`, `preferred_username` to `nickname`, `picture` to `avatar`, and `name`,
`email`, and `email_verified` to the fields of the same name, keeping every claim in `raw` so you
can read extras like GitLab's `groups`. Include the `openid` scope so the provider returns them.

Give the server's address its own configuration section, then register the driver — the closure
receives your application's configuration:

```rust
// src/config/services.rs
#[derive(Debug, Clone, Section)]
pub struct GitLabConfig {
    #[env("GITLAB_URL", default = "https://gitlab.com")]
    pub url: String,
}

// src/app.rs
app.social().extend("gitlab", |config| GitLab {
    url: config.section::<GitLabConfig>().url.clone(),
});
```

Laravel reads the provider's credentials from environment variables named after it, replacing `-`
with `_`, so `gitlab-work` reads `GITLAB_WORK_CLIENT_ID` and `GITLAB_WORK_CLIENT_SECRET`. Until
both are set the provider's routes return `404` and log a warning naming the missing variables.

Registering under `google`, `github`, or `microsoft` replaces Laravel's built-in driver. In a
package, call `app.social().extend(..)` from the service provider's `register` method; application
registrations run after packages, so an application can always override a package's provider.

For a provider with its own JSON format instead of OpenID Connect claims, fetch the profile with
the HTTP client inside `user` and map it onto a `social::Profile` (`id`, `name`, `nickname`,
`email`, `avatar`, `raw`). Laravel attaches the provider name and access token to build the
`social::User`. If `user` returns an error or an empty `id`, the login fails with `502` and the
error is reported. Only set `verified: true` when the provider explicitly reports verification,
since account linking relies on it. `tokens.access_token()` gives the token for those calls, and
`tokens.id_token()` decodes an OpenID Connect ID token (Laravel verifies it was issued to your
client ID; your `user` method should still verify its `iss` claim).

### Testing social login

`social::fake()` replaces every provider for as long as you hold the handle it returns: redirects
go to a fake URL and `social::user` returns the user you gave it, without asking the provider or
checking the session. Build that user with `social::User::fake(provider_id)`, and use
`assert_redirected` to check the redirect went to a provider:

```rust
use laravel::auth::social::{self, Provider};
use laravel::testing::prelude::*;

#[laravel::test]
async fn people_can_sign_up_with_google(app: Application) {
    let social = social::fake().with(
        Provider::GOOGLE,
        social::User::fake("google-123")
            .name("Taylor Otwell")
            .verified_email("taylor@laravel.com"),
    );

    app.get("/auth/google/redirect").await.assert_redirect();

    social.assert_redirected(Provider::GOOGLE);

    let response = app.get("/auth/google/callback").await;

    response.assert_redirect_to("/dashboard");

    app.get("/dashboard").with_cookies_from(&response).await.assert_ok();

    app.assert_database_has(
        "users",
        json!({ "email": "taylor@laravel.com", "provider_id": "google-123" }),
    ).await;
}
```

A fake user's `raw` is `null`, so code reading it (like the `hd` check) finds no claims and
refuses the user — give it the claims the provider would send with `.raw(json!({ "hd": "example.com" }))`.
Use `unverified_email` instead of `verified_email` for an unverified arrival, and
`social::fake().denied(Provider::MICROSOFT)` for a user who cancels:

```rust
let _social = social::fake().denied(Provider::MICROSOFT);

app.get("/auth/microsoft/callback").await.assert_redirect_to("/login");
```

`social::fake()` also accepts the names of providers you add: `.with("gitlab", social::User::fake("1234"))`.

## Testing authentication

```rust
use laravel::testing::prelude::*;

#[laravel::test]
async fn the_dashboard_greets_the_user(app: Application) -> laravel::Result<()> {
    let user = User::factory().create().await?;

    app.get("/dashboard")
        .acting_as(&user)
        .await
        .assert_ok()
        .assert_see(&format!("Hello, {}", user.name));

    Ok(())
}
```

`acting_as` works on routes a request guard protects too, without running the guard. To test
logging in itself, post the credentials to your login route and carry the session cookie forward:

```rust
#[laravel::test]
async fn users_can_log_in(app: Application) -> laravel::Result<()> {
    let user = create!(User::factory() { password: "password" }).await?;

    let response = app
        .post("/login")
        .form([("email", user.email.as_str()), ("password", "password")])
        .await;

    response
        .assert_redirect_to("/dashboard")
        .assert_authenticated_as(&user);

    app.get("/dashboard")
        .with_cookies_from(&response)
        .await
        .assert_ok();

    Ok(())
}
```

`assert_authenticated` verifies that a user is signed into the session, `assert_authenticated_as(&user)`
verifies which user, and `assert_guest` confirms nobody is authenticated (for example after a wrong
password). `with_cookies_from(&response)` carries the response's session cookie into the next
request.

Guides: <https://laravel.com/rust/docs/authentication> ·
<https://laravel.com/rust/docs/authorization> ·
<https://laravel.com/rust/docs/session> ·
<https://laravel.com/rust/docs/cookies> ·
<https://laravel.com/rust/docs/csrf> ·
<https://laravel.com/rust/docs/hashing> ·
<https://laravel.com/rust/docs/encryption> ·
<https://laravel.com/rust/docs/passwords> ·
<https://laravel.com/rust/docs/verification> ·
<https://laravel.com/rust/docs/social-login>
