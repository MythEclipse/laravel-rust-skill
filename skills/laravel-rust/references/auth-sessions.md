> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Authentication, authorization, sessions, and security

Official guides: `authentication`, `authorization`, `session`, `cookies`, `csrf`,
`hashing`, `passwords`, `verification`, `encryption`, `social-login`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Hand-rolling login state in session keys. ✅ Derive `Authenticatable`, register `auth.session::<model::Users<User>>()`.
- ❌ Writing a `Users` provider for a model. ✅ `model::Users` is the provider for any model deriving `Authenticatable`; implement `UserProvider` only for non-model sources.
- ❌ Serializing `PasswordHash` or `RememberToken`. ✅ Neither implements `Serialize`, so the model won't compile until you `#[serde(skip)]` both — which is exactly what keeps them out of responses.
- ❌ Comparing passwords or hashing by hand. ✅ `hash::make` / `hash::check`; `create!`/`update!` hash plain passwords assigned to `PasswordHash` columns automatically.
- ❌ Storing third-party tokens in plaintext. ✅ `crypt::encrypt_string`; decryption tries `APP_KEY` then each `APP_PREVIOUS_KEYS` entry, so rotation stays readable.
- ❌ Logging in without rotating the session ID (fixation). ✅ `session.regenerate()` on login, `session.invalidate()` on logout.
- ❌ Taking `Session` on a route outside the `web` group. ✅ Only `web` runs `StartSession`; elsewhere the request fails with `500`.
- ❌ Guarding admin routes with an inline check per handler. ✅ `Authenticate` middleware, or `Authenticate::via::<MyGuard>()` for stateless auth.
- ❌ Expecting `419 Page Expired` on CSRF failure. ✅ Since 0.3.0 it is `403` with an `X-CSRF-Error: token-mismatch` header.

## User type

```rust
use laravel::auth::{Authenticatable, RememberToken};
use laravel::hash::PasswordHash;
use laravel::model::model;
use laravel::time::Timestamp;

#[model]
#[derive(Authenticatable)]
pub struct User {
    pub id: i64,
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
`remember_token` fields. Login is by email unless a field carries `#[auth(username)]`. The
`users` table needs a `password` column and a nullable `remember_token`
(`table.remember_token()`).

## Registering the guard

```rust
use laravel::model;

use crate::models::User;

Application::configure()
    .with_auth(|auth, _| {
        auth.session::<model::Users<User>>();
    })
```

One session guard per application for one user type. For admins, store the role on `User` and
check it in a policy.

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

`remember` issues an encrypted cookie valid for 400 days that signs the user back in after
their session expires.

### Throttling logins

```rust
use laravel::rate_limit::{self, Limit};
use laravel::validation::ValidRequest;

pub async fn login(auth: Auth<User>, login: ValidRequest<Login>) -> laravel::Result<Redirect> {
    let limit = Limit::per_minute(5);
    let key = format!("login:{}|{}", login.email.to_lowercase(), login.request().ip());

    rate_limit::check(&key, limit).await??;

    if let Err(error) = auth.attempt(&login.email, &login.password).remember(login.remember).await {
        rate_limit::hit(&key, limit).await?;
        return Err(error);
    }

    rate_limit::clear(&key).await?;

    Ok(Redirect::intended(dashboard::show, ()))
}
```

`check` verifies capacity without counting, `hit` counts a failure, `clear` resets on success.

### Other login paths

| Task | Call |
|---|---|
| Log in a user you already have | `auth.login(&user).await?` (also `.remember(bool)`) |
| Verify without logging in | `let Some(user) = auth.validate(&email, &password).await? else { .. }` |
| Fail with a field error | `invalid!(email => "These credentials do not match our records.")` |
| Log out | `auth.logout().await?` |
| Log out other devices | `auth.update_password(&form.password).await?` |
| Change password | `auth.update_password(&form.password).await?` (after `current_password` validation) |

`update_password` hashes and stores the password, refreshes the signed fingerprint on the
current device, and logs out every other session and remember-me cookie.

## Reading the current user

| Argument / call | Behaviour |
|---|---|
| `Authenticated<User>` | The user; redirects guests to the login page |
| `auth.user().await?` | `Option<User>`, for pages guests also see |
| `auth.check().await?` | `bool` |
| `auth.id().await?` | `Option<Id>` |
| `request.user().await?` | `Option<User>` |
| `request.authenticated().await?` | `bool` |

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

Mark the pages the framework redirects to:

```rust
#[laravel::auth::page(login)]            // Authenticate sends guests here
#[laravel::auth::page(home)]             // RedirectIfAuthenticated sends users here
#[laravel::auth::page(reset_password)]   // password reset email link
#[laravel::auth::page(verification_notice)]
#[laravel::auth::page(verify_email)]
```

On logout with Inertia, call `inertia.clear_history()` so the back button can't reveal a
cached page.

## Stateless authentication

```rust
use laravel::auth::{Authenticate, RequestGuard};

#[singleton]
pub struct ApiTokens;

// impl RequestGuard for ApiTokens { async fn user(&self, request: &Request) -> .. }

route.middleware(Authenticate::via::<ApiTokens>()).group(|route| {
    route.get("/me", users::me);
});
```

Store a hash of each API token, never the plaintext.

## Authorization

```rust
use laravel::auth::policy;

pub struct PostPolicy;

#[policy]
impl PostPolicy {
    pub fn update(user: &User, post: &Post) -> bool {
        user.id == post.user_id
    }
}
```

| Return type | Meaning |
|---|---|
| `bool` | Allow / deny |
| `Access::allow()` | Allow |
| `Access::deny("message")` | Deny with a message |
| `Access::deny_as_not_found()` | Deny as a `404` |
| `Access::deny_with_status(401)` | Deny with a specific status |
| `laravel::Result<Access>` | Async check |

Abilities without a record take only the user: `pub fn create(user: &User) -> bool`. Guests:
`pub fn view(user: Option<&User>, post: &Post) -> bool`. Administrators:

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

Checking:

```rust
user.authorize(PostPolicy::update, &post).await?;
user.authorize(PostPolicy::create, ()).await?;
user.authorize(PostPolicy::move_to, (&post, &category)).await?;
auth.authorize(PostPolicy::view, &post).await?;
```

In a form, authorize before validating:

```rust
#[laravel::input]
#[validate(authorize(PostPolicy::update, route("post")))]
pub struct UpdatePost { .. }
```

`route` (bare) infers the parameter from the policy's model type. Share abilities with Inertia
through a shared prop. For non-user actors, `impl Authorizable for Team {}` then
`team.authorize(..)`.

## Sessions

```rust
pub async fn show(session: Session) -> String {
    let theme: Option<String> = session.get("theme");
    format!("You're using the {} theme", theme.as_deref().unwrap_or("light"))
}
```

| Call | Does |
|---|---|
| `session.get::<T>("key")` | `Option<T>`; dot paths reach nested values (`"settings.theme"`) |
| `session.put("key", value)` | Store; creates nested objects |
| `session.has("key")` / `exists("key")` | Presence checks |
| `session.pull::<T>("key")` | Read and remove |
| `session.all()` | Everything |
| `session.flash("status", "..")` | Available for the next request only |
| `session.reflash()` / `keep([..])` | Extend flashed data |
| `session.now("status", "..")` | Available in this request |
| `session.forget("key")` / `flush()` | Remove one / everything (keeps the CSRF token) |
| `session.regenerate()?` | New ID + CSRF token (on login) |
| `session.invalidate()?` | Destroy and regenerate (on logout) |
| `session.token()` | The CSRF token |

The session is saved after the handler returns, before the body is sent — with a streamed
response, make changes before returning the stream.

Configuration: `SESSION_DRIVER` (`cookie`, `file`, `database`, `redis`, `memory`),
`SESSION_LIFETIME`, `SESSION_ENCRYPT`, `SESSION_COOKIE`, `SESSION_DOMAIN`,
`SESSION_SECURE_COOKIE`, `SESSION_SAME_SITE`, `SESSION_EXPIRE_ON_CLOSE`. The database driver
needs a `sessions` table — `laravel::session::table!()` in a migration. Custom stores:
implement `SessionStore` and register with `app.sessions().extend("memcached", ..)`.

## CSRF

The `web` group's `PreventRequestForgery` skips `GET`/`HEAD`/`OPTIONS` and accepts a request
whose `Sec-Fetch-Site` header says it is same-origin. Otherwise the request must carry the
session's token, or it gets `403` with `X-CSRF-Error: token-mismatch`.

Forms include `{{ csrf_field() }}`. JavaScript reads the `XSRF-TOKEN` cookie and sends it back
as `X-XSRF-TOKEN`; Axios and Inertia do this automatically. Exclude a URI when a third party
can't send a token:

```rust
use laravel::http::middleware::PreventRequestForgery;

route.post("/webhooks/stripe", webhooks::stripe)
    .without_middleware::<PreventRequestForgery>();
```

## Hashing

```rust
let hash = laravel::hash::make("correct horse battery staple").await?;
assert!(laravel::hash::check("correct horse battery staple", &hash).await);
```

Bcrypt cost comes from `BCRYPT_ROUNDS` (default 12). `create!`/`update!` hash a plain password
assigned to a `PasswordHash` column automatically, so `hash::make` is only needed outside a
model write. Tests hash with fewer rounds. Use `hash::needs_rehash` to know when to upgrade a
stored hash.

## Encryption

- `crypt::encrypt_string` / `decrypt_string` with `APP_KEY`; `encrypt` / `decrypt` for any
  serializable value as JSON.
- `Encrypted<T>` marks a model column encrypted at rest.
- Rotation: decryption tries `APP_KEY` then each key in `APP_PREVIOUS_KEYS`.
- `Encrypter::new([7; 32], Cipher::Aes256Cbc)?` builds an explicit-key encrypter (AES-CBC with
  HMAC-SHA256, or GCM).

## Email verification and password reset

`RequireVerifiedEmail` middleware blocks unverified users; `EmailVerification` sends the link
and `VerificationEmail` renders it. `Passwords` sends reset links and handles resets;
`ResetPasswordEmail` renders the message. Both use the `#[laravel::auth::page(..)]` marks above.

Guides: <https://laravel.com/rust/docs/authentication> ·
<https://laravel.com/rust/docs/authorization> ·
<https://laravel.com/rust/docs/session> ·
<https://laravel.com/rust/docs/csrf> ·
<https://laravel.com/rust/docs/hashing> ·
<https://laravel.com/rust/docs/encryption> ·
<https://laravel.com/rust/docs/passwords> ·
<https://laravel.com/rust/docs/verification>
