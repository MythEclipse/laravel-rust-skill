> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Validation

Modules: `validation`, attribute macro `#[laravel::input]`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Manual `if` chains over raw input in the handler body. ✅ Describe input as a struct with `#[validate(..)]` rules, derive `Validate`, take `Valid<T>` — the handler runs only when the input passes; a JSON request gets a `422`, a browser form gets a redirect back with errors and old input.
- ❌ `Option<String>` for PATCH-style partial input — it can't tell a missing field from null. ✅ `Sometimes<T>`: missing decodes as `Missing`, null as `Null`, and with `#[laravel::input]` the field gets `#[serde(default)]` so even plain `serde_json` decodes a missing field as `Missing`.
- ❌ `flatten` or `deserialize_with` fields under the derive — unsupported. ✅ Write a manual `Validate` implementation for that struct.
- ❌ Dots in field names — a dot means nesting in a rule path. ✅ Nest via nested structs; the derive applies child rules through structs, wrappers, lists, sets, maps, tuples, and type aliases.
- ❌ `unique` or `current_password` inside `Validate::validate` / `Rules::validate` — those rules read the request (route params, logged-in user) and fail there with a `500`. ✅ Run them through `Valid<T>` in a handler. `ignore = user` and `current_password` also need a session guard; without one they fail with a `500` whose message names the fix.
- ❌ Sending decimals through `untagged` enums or `flatten` fields — serde buffering may convert numbers through floating point before a `Decimal` sees them. ✅ Send decimals on those paths as quoted strings.
- ❌ Ad-hoc structs validated by hand. ✅ `#[laravel::input]` + `request.parse::<T>()?`, with `Option::or_abort(422)?` on optional fields.

## API surface

`validation` — derive `Validate`; extractor `Valid<T>`; `Rule` (built-in rules); `ValidationRule` (custom rules); `Rules` (rules built at runtime); `Sometimes<T>`; `DatabaseRules` trait providing `Rule::unique` and `Rule::exists`; builders `Unique` and `Exists`.

Behavior documented on the module page:

- `Valid` reads the query string and body after input middleware (`TrimStrings`, `ConvertEmptyStringsToNull`). Input decodes first, rules then validate the decoded values; presence rules like `required` and `accepted` still check submission. Decoding and rule errors are listed together; validation stops once 1,000 fields have failed.
- Derive supports named structs and serde's `rename`, `rename_all`, `alias`, `default`, `skip`.
- In `#[validate(..)]`, reference other fields by Rust name without quotes — `required_if(shipping.country, "US")`, `after(starts_at)` — every segment compile-checked, resolving to the serde-renamed input name. Hand-built `Rules` name fields by input names. `required_if` does nothing when the other field is missing; numeric and date comparisons fail when it's missing, null, or malformed.
- Old input (failed validation, `invalid!`, `Redirect::with_input`, `View::with_input`) leaves out top-level `password`, `password_confirmation`, `current_password`, uploaded files, and every `Password` field of the validated type plus its `_confirmation`.

`#[laravel::input]` (attribute macro) — declares a struct a request fills: derives `Deserialize` and `Validate`; with `fills = Model` it also derives `Fill` with `#[fills(Model)]`; each `Sometimes` field gets `#[serde(default)]`; the struct's other attributes stay as written.

## Worked example

Rules on fields, `Valid<T>` in the handler:

```no_run
use laravel::validation::{Valid, Validate};
use serde::Deserialize;

#[derive(Deserialize, Validate)]
#[validate(anyone)]
struct NewUser {
    #[validate(
        required.message("Please enter your :attribute."),
        max_length(100),
        label = "display name",
    )]
    name: String,
    #[validate(required, email)]
    email: String,
    #[validate(url("https"))]
    website: Option<String>,
    #[validate(between(0.0, 5.0))]
    rating: Option<f64>,
}

async fn store(Valid(user): Valid<NewUser>) -> String {
    format!("Hello, {}", user.name)
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/validation/index.html

Partial updates with `Sometimes` via `#[laravel::input]`:

```rust
use laravel::validation::{Sometimes, Valid};

#[laravel::input]
#[validate(anyone)]
pub struct EditProfile {
    #[validate(required, max_length(255))]
    pub name: Sometimes<String>,
    #[validate(max_length(1000))]
    pub bio: Sometimes<Option<String>>,
}

async fn update(Valid(input): Valid<EditProfile>) -> &'static str {
    if input.bio.is_null() { "Removed the bio" } else { "Saved" }
}

let input: EditProfile = serde_json::from_str(r#"{"bio": null}"#).unwrap();
assert!(input.name.is_missing());
assert!(input.bio.is_null());
```

https://docs.rs/laravel-rust/0.1.1/laravel/attr.input.html

Manual parse path with `or_abort` on an optional field:

```rust
use laravel::prelude::*;

#[laravel::input]
struct Profile {
    name: Option<String>,
}

async fn show(request: Request) -> laravel::Result<Redirect> {
    let name = request.parse::<Profile>()?.name.or_abort(422)?;
    # let _ = name;
    Ok(Redirect::back())
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/prelude/index.html

## Configuration

- No feature flags or env vars documented on these pages.
- Request-reading rules need their prerequisites: `unique` with `ignore = route::<Team>("team")` or a `filter` reading `route::<Project>("project")` needs the request; `ignore = user` and `current_password` need the session guard's user.
- `#[laravel::input]` has no options beyond `fills = Model`.
