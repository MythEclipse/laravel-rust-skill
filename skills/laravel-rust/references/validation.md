> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Validation

Official guide: `validation`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ A validated request type without `anyone`, `authenticated`, or `authorize(..)`. ✅ Every request type states who may submit it — otherwise it doesn't compile.
- ❌ `Valid<T>` anywhere but last. ✅ It reads the body, so it must be the final argument (use `ValidRequest<T>` when you need the request too).
- ❌ `Option<T>` to detect "field not sent". ✅ Use `Sometimes<T>` for JSON `PATCH`/Inertia partial forms — `Option` can't tell absent from empty.
- ❌ `f64` for money. ✅ `laravel::numeric::Decimal` — exact, never rounded.
- ❌ Comparing numeric fields with a literal (`gte(5)`). ✅ `gt/gte/lt/lte` name another **field**; use `min_value`/`max_value`/`between` for literals.
- ❌ `one_of("Published")` for an enum. ✅ Rules compare the Serde name, so write `one_of("published")`.
- ❌ Forgetting `#[serde(default)]` on an optional `bool` checkbox. ✅ An unchecked checkbox isn't submitted at all, so it fails `required`.
- ❌ Validating a `String` with `exists(Category::id)`. ✅ The field type must match the column type — it won't compile otherwise.
- ❌ `unique` / `current_password` inside a hand-written `Validate` impl. ✅ They read the request (route params, logged-in user); run them through `Valid<T>` in a handler.
- ❌ Sending `Decimal` through `untagged` enums or `flatten` fields. ✅ Serde buffering may pass numbers through floating point first — send decimals there as quoted strings.

## Quickstart

```rust
// src/routes/web.rs
route.get("/posts/create", posts::create);
route.post("/posts", posts::store);
```

```rust
// src/http/handlers/posts.rs
use laravel::model::create;
use laravel::prelude::*;

use crate::models::Post;

#[laravel::input(fills = Post)]
#[validate(anyone)]
pub struct StorePost {
    #[validate(required, max_length(255), unique(Post::title))]
    title: String,
    #[validate(required)]
    body: String,
}

pub async fn store(Valid(form): Valid<StorePost>) -> laravel::Result<Redirect> {
    let post = create!(Post { ..form }).await?;

    Ok(redirect!(show, post.id))
}
```

`#[laravel::input(fills = Post)]` derives `Deserialize` and `Validate` and makes the struct a
**fill struct**: only its declared fields may be written, so a submitted `is_admin=1` is
ignored. `..form` copies them into the new model.

When the handler also needs the request:

```rust
use laravel::validation::ValidRequest;

pub async fn store(input: ValidRequest<StorePost>) -> laravel::Result<Redirect> {
    let (form, request) = input.into_parts();

    let post = create!(Post { ip_address: request.ip().to_string(), ..form }).await?;

    Ok(redirect!(show, post.id))
}
```

## Optional and absent fields

| Declaration | Means |
|---|---|
| `Option<T>` | Field may be empty; `TrimStrings` + `ConvertEmptyStringsToNull` turn `""` into `None` |
| `Sometimes<T>` | `Missing` when the request leaves it out (all rules skipped, even `required`); `Present(T)` when sent |
| `Sometimes<Option<T>>` | A sent-but-empty value is `Present(None)` |

`Sometimes` helpers: `present()` → `Option<&T>`, `is_missing()`, `is_null()`. Saving a fill
struct skips every `Missing` field, so those columns keep their current values.

## Enums, IDs, transforms

```rust
#[derive(Clone, Copy, Debug, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Visibility { Draft, Published }

#[derive(Clone, Copy, Debug, Deserialize, Newtype)]
pub struct CategoryId(i64);

#[laravel::input]
pub struct StorePost {
    #[validate(required, max_length(255))]
    title: String,
    visibility: Visibility,           // accepts "draft" / "published" only
    #[validate(min_value(1))]
    category_id: CategoryId,
}
```

`#[transform(lowercase)]` normalizes casing before validation **and** storage — use it on
emails so `unique` behaves the same on case-insensitive MySQL collations and exact
PostgreSQL/SQLite.

## Stopping early

`bail` stops a field at its first failure. Use it with list rules so a too-long list fails
before per-item queries run:

```rust
#[validate(bail, max_items(20), each(exists(Tag::id)))]
tag_ids: Vec<i64>,
```

## Rules reference

### Text and choices
`string`, `min_length(3)`, `max_length(255)`, `one_of("draft","published")`,
`not_one_of("admin","root")`, `confirmed`, `same(email)`, `different(username)`, `alpha`,
`alpha_num`, `alpha_dash`, `ascii`, `lowercase`, `uppercase`, `starts_with("+1","+44")`,
`ends_with(".jpg",".png")`, `doesnt_start_with("_")`, `doesnt_end_with(".exe")`,
`digits(4)`, `digits_between(4,6)`, `min_digits(4)`, `max_digits(6)`.
Lengths count characters, not bytes; limits are inclusive.

### Numbers
`min_value(1)`, `max_value(100)`, `between(0.0,5.0)`, `gt(minimum)`, `gte(minimum)`,
`lt(price)`, `lte(price)`, `decimal(2)`, `decimal(2,4)`, `multiple_of(12)`.
These accept numbers sent as text (`"12.50"`). `decimal` counts the places the user wrote:
with `decimal(2)`, `"12.50"` passes and `"12"`, `"12.5"`, `"12.500"` fail.

### Dates and times
`date`, `datetime` (RFC 3339 with offset), `date_format("%d/%m/%Y")`, `timezone`,
`after(starts_on)`, `after_or_equal(..)`, `before(..)`, `before_or_equal(..)`,
`date_equals(..)`, `after_today`, `today_or_after`, `before_today`, `today_or_before`.
A `civil::Date` field checks `date` on its own; a `Timestamp` field checks `datetime`.
`<input type="datetime-local">` has no offset, so validate it with
`date_format("%Y-%m-%dT%H:%M")`. The comparison rules understand only the standard formats.

### Formats
`email`, `url`, `url("https","wss")`, `uuid`, `uuid(7)`, `ulid`, `ip`, `ipv4`, `ipv6`,
`mac_address`, `hex_color`, `json`, `base64`, `regex(r"\A[A-Z]{3}\z")`, `not_regex(..)`.
Prefer typed fields (`IpAddr`, `Uuid`, `Ulid`) over the `ip`/`uuid`/`ulid` rules — the type
checks the format and you receive the parsed value. Rust regex has no look-around or
backreferences, and patterns match anywhere, so anchor with `\A`…`\z`.

### Presence and acceptance
`required`, `filled`, `present`, `missing`, `prohibited`, `accepted`
(`"yes"`,`"on"`,`"1"`,`1`,`true`,`"true"`), `declined`. These check missing/empty fields,
unlike other rules, and a failure skips the field's later rules (`prohibited` excepted).

### Database records
```rust
#[validate(required, max_length(255), unique(Post::slug))]
#[validate(required, exists(Category::id))]
#[validate(required, email, unique(User::email, ignore = user))]
#[validate(required, unique(Team::name, ignore = route("team")))]
#[validate(required, exists(Category::id, filter = Category::archived_at.is_null()))]
#[validate(required, exists(Label::id, filter = Label::project_id.eq(route::<Project>("project"))))]
```
Without a model, pass table then column: `exists("categories","id")`; `unique("posts")` on
`slug` checks `posts.slug`. Combine `&`, `|`, `!` in filters. `ignore = user` needs a session
or request guard.

### Passwords
`password` applies your app's default rules (8 characters minimum). Configure once:

```rust
Application::configure()
    .with_services(|app| {
        app.instance(PasswordRule::min(8).letters().mixed_case().numbers());
    })
```

Builders: `min(8)`, `max(64)`, `letters()`, `mixed_case()`, `numbers()`, `symbols()`.
`current_password` verifies the logged-in user's existing password.

### Files
`file`, `image`, `mimes(..)`, `max(..)` — see the guide for the exact list.

## Conditional rules

`required_if(delivery,"ship")`, `required_unless`, `required_with(a,b)`,
`required_with_all`, `required_without`, `required_without_all`, `required_if_accepted`,
`required_if_declined`, `prohibited_if`, `prohibited_unless`, `prohibits(a,b)`,
`accepted_if`, `declined_if`, plus `present_*`/`missing_*` variants. The named field belongs
to the same struct; reach nested fields with dot paths (`required_if(shipping.country,"US")`).
Field references in `#[validate(..)]` are Rust names, compile-checked, and resolve to the
Serde-renamed input name.

## Nested objects and lists

Declare a nested `#[laravel::input]` struct as a field type; its own rules run. For lists:

```rust
#[validate(
    max_items(10).message("Choose at most :max tags."),
    distinct.message("Choose a different name for each tag."),
    each(
        required.message("Tag #:position can't be blank."),
        max_length(50),
    )
    .label("tag"),
)]
tags: Vec<String>,
```

`each(..)` checks one item; rules outside it check the whole list. `contains(..)` and
`distinct` also operate on the list.

## Custom messages and labels

```rust
#[validate(
    required.message("Please enter your :attribute."),
    email,
    label = "email address",
)]
email: String,
```

Placeholders: `:attribute`, `:Attribute`, `:ATTRIBUTE`, `:min`, `:max`, `:digits`,
`:other`, `:date`, `:value`, `:values`, `:format`, `:index`, `:position`. Replace a type
mismatch message with `invalid = ".."`.

## Custom rules

```rust
use laravel::validation::{Field, RuleError, ValidationRule};

pub struct Slug;

impl ValidationRule for Slug {
    async fn validate(&self, field: &Field<'_>) -> Result<(), RuleError> {
        match field.value.and_then(|value| value.as_str()) {
            Some(value) if value.chars().all(|c| c.is_ascii_lowercase() || c == '-') => Ok(()),
            _ => Err(field.reject("The :attribute field must be a slug.")),
        }
    }
}

#[validate(required, max_length(100), Slug)]
slug: String,
```

No registration. `Field` exposes `value` (`as_str`, `as_file`, …), `name`, `get("other")`
for a sibling field, and `input` for the whole request. In code, wrap with `Rule::custom(Slug)`.

## Validating in a handler

```rust
let form: StorePost = request.validate().await?;   // redirect+errors, or 422 JSON
```

To own the failure, match `ValidationError::Invalid(errors)` (render a fragment with
`.with_errors(errors).with_input(&request)`) or `ValidationError::Failed(error)` (return it
with `?`). Business checks that rules can't express go after validation, reporting with
`invalid!(field => "message")`.

## Responses

| Request kind | Result |
|---|---|
| Browser form on a `web` route | Redirect back with errors + old input in the session |
| Inertia form | Same redirect; errors arrive in the `errors` prop |
| JSON client or `api` route | `422` with `{"message": "...", "errors": {"field": ["..."]}}` |
| Browser, no session | `422` error page |

Nested field keys use dots (`author.name`). Old input never includes uploaded files or
`password`, `password_confirmation`, `current_password`, or any `Password` field — the user
re-enters those. Use `dont_flash` to keep other fields out of the session. In MiniJinja
templates use `error('title')` and `old('title', '')`.

## Rules in code

```rust
impl ValidatesRequest for StoreInvitation {
    async fn authorize(request: &Request) -> laravel::Result<bool> {
        Ok(request.authenticated().await?)
    }

    async fn rules(&self, request: &Request, rules: Rules) -> laravel::Result<Rules> {
        let team: i64 = request.route("team").and_then(|id| id.parse().ok()).or_abort(404)?;

        Ok(rules.field(
            "email",
            (Rule::max_length(255), Rule::unique(Member::email).filter(Member::team_id.eq(team))),
        ))
    }
}
```

`Rule::` builders chain `.ignore(..)` and `.filter(..)`. A builder's type differs from other
rules, so combine it in a **tuple**, not an array.

Guides: <https://laravel.com/rust/docs/validation>
