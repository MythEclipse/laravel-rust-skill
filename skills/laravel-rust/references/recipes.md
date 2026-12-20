> Verified against the laravel-rust 0.4.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-19 — the recipes were compile-checked against 0.3.0 and re-checked against the 0.4.0 docs; re-verify before relying on signatures if the project pins a different 0.4.x.

# Worked combinations and gotchas

Compact recipes for the patterns that took a compile round-trip to get right. The per-area
guides (`references/models-db.md`, `references/routing-http.md`, ...) carry the full API; this
file is the assembly order.

## Children, many-to-many, and belongs_to writes

```rust
// has_many child from a loaded parent
create!(issue.comments() { body: &form.body, user: view.signed_in() }).await?;

// belongs_to_many: ids as Vec<u64> work for both attach and sync
issue.labels().attach(vec![label.id]).await?;
issue.labels().sync(ids).await?;          // replaces the whole set; empty Vec clears it
issue.assignees().sync(ids).await?;

// nullable belongs_to: create without it, then set the column
let mut issue = create!(Issue { repository: &repo, number, title: &form.title, .. }).await?;
update!(issue { milestone_id: form.milestone_id }).await?;   // Some(id) or None both fine
```

`create!` needs a mutable binding when it is followed by `update!`. Default join-table names come
from the two model names in alphabetical order (`issue_label`, `issue_user`) with
`<model>_id` keys — pass `table = .., foreign_join_key = .., related_join_key = ..` only to override.

## Relation filters, eager loads, counts

```rust
// filter by a belongs_to_many row
condition = condition & Issue::labels.exists_where(Label::id.eq(label_id));

// nested eager load + aggregate
Issue::query().filter(condition)
    .with(Issue::author)
    .with(Issue::comments.with(IssueComment::user))
    .with_count(Issue::comments)
    .order_by(Issue::number.desc())
    .limit((PER_PAGE + 1) as u64).offset(offset).get().await?;

let count = issue.comments.count();     // real count after with_count; bind it BEFORE moving fields
let loaded = issue.author.try_loaded().expect("eager loaded");   // &User from BelongsTo
```

`limit`/`offset` take `u64`; an `order_by(column.desc())` gives newest-first, which flips what
`issues.0` is in tests. `is_in(Vec<T>)` / `ne(v)` exist for IN and `<>`.

## Enum and date columns

```rust
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "lowercase")]
pub enum IssueState { Open, Closed }        // matches table.enumeration("state", ["open", "closed"])

#[laravel::query]                            // Option<IssueState> parses from ?state=closed
pub struct IssueFilters { pub state: Option<IssueState>, #[default = 1] pub page: u32 }

pub due_on: Option<laravel::time::civil::Date>,   // table.date("due_on").nullable()
```

Parse a date input with `value.parse::<laravel::time::civil::Date>()` and turn the failure into
`invalid!(due_on => "..")`; empty string means `None` (so take `Option<String>` from the form).

## Guest-or-user pages and shared access

One `Access` struct (`repository`, `owner`, `user: Option<User>`, `role: Option<RepositoryRole>`) with
`load(auth, ..)` for pages and `load_for(Some(user), ..)` for authenticated handlers keeps public
and signed-in routes on the same helper. Never call a panicking `signed_in()` accessor on a route
the guest middleware allows — compute `can_edit`/`can_delete` props with
`user.as_ref().is_some_and(|u| ..)`.

## Redirects between handler modules

`redirect!(super::issues::show, &owner.username, &repo.name, number)` works from another handler
module and resolves by handler identity, not URI. `Redirect::back()` depends on `Referer`, so in
tests add `.from(url)`; when the target page is known, redirect to it explicitly.

## Google OAuth login with an env allowlist

Keep the allowlist in your own config section so `with_envs` in tests works the same as `.env`
in production (don't read `std::env::var` in handlers — test overrides live in the config `Env`):

```rust
// src/config/services.rs
#[derive(Debug, Clone, Section)]
pub struct Auth {
    #[env("GOOGLE_ALLOWED_EMAILS")]
    pub google_allowed_emails: Option<String>,
}

// helpers
pub fn google_enabled() -> bool {
    laravel::config().social.client("google").is_some() // reads GOOGLE_CLIENT_ID/SECRET
}

pub fn is_allowed_email(email: &str) -> bool {
    let email = email.trim().to_ascii_lowercase();
    let Some(entries) = laravel::config().section::<Auth>().google_allowed_emails.clone() else {
        return false; // empty allowlist denies everyone
    };
    entries.split([',', ';', '\n']).map(str::trim).filter(|e| !e.is_empty()).any(|e| {
        let e = e.to_ascii_lowercase();
        e == email || e.strip_prefix("*@").is_some_and(|d| email.rsplit_once('@').is_some_and(|(_, h)| h == d))
    })
}
```

Assembly order:

1. Forward migration: `table.string("password").nullable().change()`, add nullable `provider`,
   `provider_id`, `avatar`, and `table.unique(["provider", "provider_id"])`; change the model
   `password` to `Option<PasswordHash>` and add the three optional fields (the factory still uses
   `password: "password"` and compiles).
2. Handlers: login page annotated `#[laravel::auth::page(login)]` and the home page annotated
   `#[laravel::auth::page(home)]`; `social::redirect(Provider::GOOGLE)`;
   `social::user(Provider::GOOGLE)` in the callback, reject missing `verified_email()`, check the
   allowlist before creating anything, then `auth.login(&user).remember(true)` and
   `Redirect::intended(home_handler, ())`. Flash denials with
   `Redirect::to("/login").with("status", "...")` and share `status` from `HandleInertiaRequests`.
   Logout: `auth.logout().await?` + `inertia.clear_history()`.
3. Gate UI routes with a small custom `Middleware` (not unconditional `Authenticate`) when login
   should stay optional in local dev: bypass if `!google_enabled()`, otherwise require
   `request.authenticated().await?`; on guest GET store `request.session().put("url.intended",
   request.full_url())` then redirect `/login`, or return JSON 401 when `request.expects_json()`.
4. Share auth in `HandleInertiaRequests::share`: `let user: Option<User> = request.user().await?;`
   and a JSON `auth` prop `{ user, googleEnabled }`; in the React sidebar render the user and a
   `<Link href="/logout" method="post" as="button">` (Inertia adds the CSRF token).

Testing social login (integration test file, see `references/testing.md`):

```rust
fn with_google() -> Application {
    app::testing::configure()
        .with_envs([
            ("GOOGLE_CLIENT_ID", "test-id"),
            ("GOOGLE_CLIENT_SECRET", "test-secret"),
            ("GOOGLE_ALLOWED_EMAILS", "allowed@example.com, *@team.example"),
        ])
        .create()
}

#[laravel::test(app = with_google)]
async fn allowlisted_account_signs_in(app: Application) {
    let social = social::fake().with(
        Provider::GOOGLE,
        social::User::fake("google-1").name("User").verified_email("allowed@example.com"),
    );
    app.get("/auth/google/redirect").await.assert_redirect();
    social.assert_redirected(Provider::GOOGLE);
    let response = app.get("/auth/google/callback").await;
    response.assert_redirect_to("/").assert_authenticated();
    app.get("/").with_cookies_from(&response).await.assert_ok();
    app.assert_database_has("users", json!({ "email": "allowed@example.com", "provider": "google" })).await;
}
```

A rejected callback returns `assert_redirect_to("/login")` + `assert_guest()`, and
`assert_database_missing("users", json!({ "email": "intruder@example.com" }))` proves the account
was never created. `social::User::fake("id").unverified_email(..)` covers the unverified path.

## Validation helpers

Helpers that can fail must return `laravel::Result<T>` and end with `Ok(value)` — `invalid!(field =>
"message")` is a `return Err(..)`, so it only compiles in a fn returning `Result` and must not sit
inside a closure (`unwrap_or_else`) because `return` would leave the closure with a `Result` type.

```rust
fn label_color(input: &str) -> laravel::Result<String> {
    let Some(color) = Label::normalize_color(input) else {
        invalid!(color => "Colours are six hex digits, like d73a4a.");
    };
    Ok(color)
}
```

## Route registration

Register `/issues/new` (static) before `/issues/{number}` and put login-required forms in the
`Authenticate` group; guest-readable list/show routes stay outside it. Verify with a test that
`GET /issues/new` as a guest redirects to `/login` and as a user returns the form page.

## Frontend and verification order

- `assert_inertia().component("Repositories/Issues")` fails until `resources/js/pages/Repositories/Issues.tsx`
exists — create the page before running the Rust tests that assert it.
- Browser checks need a fresh `npm run build` (page manifest), and `npm run check:fix` (vite-plus) also
formats `Cargo.toml`; `cargo add` leaves dependencies unsorted, so reorder them alphabetically after.
- `SubmitButton` from the app's `Form.tsx` renders `<button>` with no `type` attribute: in browser DOM
queries match `form button`, not `button[type=submit]`.
- App inputs rendered through `Input`/`Field` have no `name` attributes; select with
`form label:nth-of-type(n) input` or `aria-label` you set yourself.
- Issue/comment bodies are rendered server-side to HTML (`dangerouslySetInnerHTML`); raw HTML in the
Markdown is dropped, so `<script>` arrives as text.
