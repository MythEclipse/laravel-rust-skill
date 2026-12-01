> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Authentication & sessions

Modules: `auth`, `session`, `hash`, `crypt`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Hand-rolling login state in session keys.
- ✅ Derive `Authenticatable` on the user type, implement `UserProvider`, register `auth.session::<Users>()` in `src/app.rs`.
- ❌ Writing a `Users` provider for a model type.
- ✅ `model::Users` is the provider for a model that derives `Authenticatable`; implement `UserProvider` only for non-model sources.
- ❌ Comparing passwords or hashing with your own bcrypt call.
- ✅ `hash::make` / `hash::check` / `hash::needs_rehash` — bcrypt on Tokio's blocking pool; `check` also verifies `$2a$` and `$2b$`.
- ❌ Storing a third-party token in plaintext.
- ✅ `crypt::encrypt_string`; decryption tries `APP_KEY` then each key in `APP_PREVIOUS_KEYS`, so rotation keeps data readable.
- ❌ Logging in without rotating the session ID (session fixation).
- ✅ `session.regenerate()` on login, `session.invalidate()` on logout — both also issue a new CSRF token.
- ❌ Keeping data that concurrent requests change in the session.
- ✅ Overlapping requests for one session: last finisher overwrites the other's changes — keep such data in the database.
- ❌ Taking `Session` as an argument on a route outside the `web` group.
- ✅ The `web` middleware group starts sessions via `StartSession`; without it the request fails with a `500`.
- ❌ Guarding admin routes with an inline user check in each handler.
- ✅ `Authenticate` middleware (or a custom `RequestGuard` via `Authenticate::via` for non-session auth such as API keys).

## API surface

`laravel::auth`:

- `Authenticatable`: associated `Id`, `auth_id(&self) -> Id`, `auth_password(&self) -> Option<&PasswordHash>`,
  `remember_token(&self) -> Option<&str>`.
- `UserProvider`: `type User`, `find(&self, _: &Id)`, `find_for_login(&self, _: &str)`,
  `update_password(&self, _: &User, _: &PasswordHash)`, `update_remember_token(&self, _: &User, _: &str)` — all async, all `Result`.
- Registration: `Application::configure().with_auth(|auth, _| { auth.session::<Users>(); })`.
- `Auth` — handler argument to log users in and out; `Authenticate` middleware protects routes.
- `#[laravel::auth::page(..)]` marks the login page, password reset page, and logged-in home page.
- `Passwords` (reset links + resets), `ResetPasswordEmail`, `EmailVerification`,
  `VerificationEmail`, `InvalidVerificationLink`, `RequireVerifiedEmail` middleware.
- `RequestGuard` + `Authenticate::via` for non-session authentication; `auth::social` for Google/GitHub/Microsoft login.

`laravel::session`:

- `Session` (clones share the same session) — `id() -> String`, `get::<T>(key) -> Option<T>`,
  `old::<T>(path) -> Option<T>`, `has`, `exists`, `put(key, value)`, `pull::<T>(key)`,
  `forget(key)`, `flush()` (keeps the CSRF token), `all()`, `flash(key, value)`, `now(key, value)`,
  `reflash()`, `keep([...])`, `token() -> String`, `regenerate_token()`, `regenerate()`,
  `invalidate()`, `previous_url() -> Option<String>`.
- Dot-notation keys (`user.name`, `cart.items.0`); `put` creates nested objects; unserializable
  values are logged and dropped.
- `SessionStore` trait adds drivers; `StartSession` reads the session at request start and saves
  it when the response is sent. `csrf_token` / `csrf_field` put the CSRF token in forms.
- `Debug` for `Session` hides the ID (it grants the same access as the password).

`laravel::hash`:

```rust
pub async fn make(password: impl AsRef<str>) -> Result<PasswordHash, Error>
```
https://docs.rs/laravel-rust/0.1.1/laravel/hash/fn.make.html

- `make` returns the `$2y$` hash to store; fails `422 PasswordTooLong` above
  `MAX_PASSWORD_BYTES` (bcrypt would truncate); configured rounds from
  `laravel::config::hashing::Hashing::rounds`. `check(password, &hash).await -> bool`;
  `needs_rehash` says when to replace a stored hash.

`laravel::crypt`:

- `encrypt_string` / `decrypt_string` with the application's `APP_KEY`;
  `encrypt` / `decrypt` for any serializable value, as JSON.
- `Encrypter` for explicit keys: `Encrypter::new([7; 32], Cipher::Aes256Cbc)?` — AES in CBC mode
  with an HMAC-SHA256 MAC, or GCM (`Cipher`), into a base64-encoded JSON payload.

## Worked example

```no_run
# mod app {
# use laravel::auth::{Authenticatable, UserProvider};
# use laravel::hash::PasswordHash;
# #[derive(Clone)] pub struct User;
# impl Authenticatable for User {
#     type Id = u64;
#     fn auth_id(&self) -> u64 { 1 }
#     fn auth_password(&self) -> Option<&PasswordHash> { None }
#     fn remember_token(&self) -> Option<&str> { None }
# }
# pub struct Users;
# impl UserProvider for Users {
#     type User = User;
#     async fn find(&self, _: &u64) -> laravel::Result<Option<User>> { Ok(None) }
#     async fn find_for_login(&self, _: &str) -> laravel::Result<Option<User>> { Ok(None) }
#     async fn update_password(&self, _: &User, _: &PasswordHash) -> laravel::Result<()> { Ok(()) }
#     async fn update_remember_token(&self, _: &User, _: &str) -> laravel::Result<()> { Ok(()) }
# }
# }
# use app::*;
laravel::Application::configure().with_auth(|auth, _| {
    auth.session::<Users>();
});
```
https://docs.rs/laravel-rust/0.1.1/laravel/auth/index.html

```no_run
use laravel::http::Redirect;
use laravel::session::Session;

async fn store(session: Session) -> Redirect {
    session.put("theme", "dark");
    session.flash("status", "Saved!");

    Redirect::back()
}
```
https://docs.rs/laravel-rust/0.1.1/laravel/session/index.html

```no_run
# async fn example() -> laravel::Result<()> {
let hash = laravel::hash::make("correct horse battery staple").await?;

assert!(laravel::hash::check("correct horse battery staple", &hash).await);
assert!(!laravel::hash::check("wrong password", &hash).await);
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/hash/index.html

```rust
use laravel::crypt::{Cipher, Encrypter};

let encrypter = Encrypter::new([7; 32], Cipher::Aes256Cbc)?;
let payload = encrypter.encrypt_string("secret")?;

assert_eq!(encrypter.decrypt_string(&payload)?, "secret");
# Ok::<(), Box<dyn std::error::Error>>(())
```
https://docs.rs/laravel-rust/0.1.1/laravel/crypt/index.html

## Configuration

- Session drivers (from `laravel::config::session::Driver`): the encrypted session cookie itself,
  files, a database table, Redis, memory, or a store an application or package registers via
  `SessionStore`.
- Hashing: bcrypt rounds come from `laravel::config::hashing::Hashing::rounds`.
- Encryption: `APP_KEY` for the active key, `APP_PREVIOUS_KEYS` for rotation.
