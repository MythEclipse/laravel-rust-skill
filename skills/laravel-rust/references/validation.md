> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# Validation

Official guide: `validation`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ A validated request type without `anyone`, `authenticated`, or `authorize(..)`. ✅ Every request type states who may submit it — otherwise it doesn't compile.
- ❌ `Valid<T>` anywhere but last. ✅ It reads the body, so it must be the final argument (use `ValidRequest<T>` when you need the request too).
- ❌ `Option<T>` to detect "field not sent". ✅ Use `Sometimes<T>` for JSON `PATCH`/Inertia partial forms — `Option` can't tell absent from empty.
- ❌ `f64` for money. ✅ `laravel::numeric::Decimal` — exact, never rounded.
- ❌ Comparing numeric fields with a literal (`gte(5)`). ✅ `gt/gte/lt/lte` name another **field**; use `min_value`/`max_value`/`between` for literals.
- ❌ `one_of("draft", "published")` (unbracketed choices). ✅ Since 0.4.0 the choices are an array: `one_of(["draft", "published"])`; for an enum pass the variants directly — `one_of([Visibility::Draft, Visibility::Published])` — and rules compare the Serde names (`"published"`).
- ❌ `required_if(ids, [1, 2])` to compare an entire array. ✅ Since 0.4.0 an array/vec/slice in a conditional rule means "any of these values"; compare a whole array with `required_if(ids, json!([1, 2]))`.
- ❌ Forgetting `#[serde(default)]` on an optional `bool` checkbox. ✅ An unchecked checkbox isn't submitted at all, so it fails `required`.
- ❌ Validating a `String` with `exists(Category::id)`. ✅ The field type must match the column type — it won't compile otherwise.
- ❌ `unique` / `current_password` inside a hand-written `Validate` impl. ✅ They read the request (route params, logged-in user); run them through `Valid<T>` in a handler.
- ❌ Sending `Decimal` through `untagged` enums or `flatten` fields. ✅ Serde buffering may pass numbers through floating point first — send decimals there as quoted strings.
- ❌ `mimes("csv")` for a CSV upload. ✅ `mimes` inspects file contents and CSV has no signature, so it rejects every CSV; use `extensions("csv")`.
- ❌ `max(..)` for upload size. ✅ `max_kilobytes(2048)` — `max` is not a size rule.
- ❌ Parsing a non-standard date by hand so you can compare it. ✅ Since 0.6.0 the comparison rules (`after`, `today_or_after`, and the rest) read a field in its own `date_format`; give both fields the same `date_format` and compare with `after(starts_on)`.
- ❌ `#[validate(distinct)]` on a single-value field. ✅ Since 0.6.0 that is a compile error; put `distinct` on the list, and to compare one field across items name it: `distinct(email)` on `invitees: Vec<Invitee>`.
- ❌ Declaring password fields as `String`. ✅ `laravel::hash::Password` keeps the plain text out of logs and old input.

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
ignored. `..form` copies them into the new model. Rules are checked in the order you write
them, and a `String` field accepts only text while a `u32` field accepts only numbers that fit
it — you don't need rules for the type.

When the handler also needs the request:

```rust
use laravel::validation::ValidRequest;

pub async fn store(input: ValidRequest<StorePost>) -> laravel::Result<Redirect> {
    let (form, request) = input.into_parts();

    let post = create!(Post { ip_address: request.ip().to_string(), ..form }).await?;

    Ok(redirect!(show, post.id))
}
```

`Valid<T>` and `Request` both read the body, so a handler can't take both. If you only need to
read the input, read its fields directly on the `ValidRequest` (`input.title`) and call
`input.request()` for the request — no `into_parts` needed.

## Optional and absent fields

| Declaration | Means |
|---|---|
| `Option<T>` | Field may be empty; `TrimStrings` + `ConvertEmptyStringsToNull` turn `""` into `None` |
| `Sometimes<T>` | `Missing` when the request leaves it out (all rules skipped, even `required`); `Present(T)` when sent |
| `Sometimes<Option<T>>` | A sent-but-empty value is `Present(None)` |

Ordinary rules like `max_length` and `date` skip missing fields and blank strings; they skip
`null` only on nullable fields. Add `required` when an empty value should fail. A
`Sometimes<String>` that is sent must hold text even without `required`; declare
`Sometimes<Option<String>>` to let a sent field be empty.

| The request | `name` (`Sometimes<String>`) | `bio` (`Sometimes<Option<String>>`) |
|---|---|---|
| Leaves out both | `Missing` | `Missing` |
| Sends `name` as `"Taylor"` | `Present("Taylor")` | `Missing` |
| Sends `bio` as `null` or blank | `Missing` | `Present(None)` |
| Sends `name` as `null` or blank | Fails: "The name field is required." | `Missing` |

`Sometimes` helpers: `present()` → `Option<&T>`, `is_missing()`, `is_null()`. Saving a fill
struct skips every `Missing` field, so those columns keep their current values.

## Enums, IDs, transforms

```rust
#[derive(Clone, Copy, Debug, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Visibility { Draft, Published, Archived }

#[derive(Clone, Copy, Debug, Deserialize, Newtype)]
pub struct CategoryId(i64);

#[laravel::input]
pub struct StorePost {
    #[validate(required, max_length(255))]
    title: String,
    #[validate(one_of([Visibility::Draft, Visibility::Published]))]
    visibility: Visibility,           // "published" passes, "archived" fails
    #[validate(min_value(1))]
    category_id: CategoryId,
}
```

Pass the allowed variants to `one_of` (you may also pass variants to `not_one_of`,
`contains`, `doesnt_contain`, and conditional rules); Laravel compares variants by their Serde
names, so `visibility=published` decodes to `Visibility::Published`. A `Newtype` wrapper accepts
and validates the same input as the type it wraps.

Since 0.6.0 `one_of` and `not_one_of` also accept a path to a constant list instead of an array
literal: `#[validate(one_of(KINDS))]` with `const KINDS: [DocumentKind; 2] = [..]`, or
`#[validate(not_one_of(Self::RESERVED_NAMES))]` with `const RESERVED_NAMES: &[&str] = &["admin", "root"]`.

`#[transform(lowercase)]` / `#[transform(uppercase)]` normalize casing **before** validation,
the dynamic `rules` hook, and storage — use it on emails so `unique` behaves the same on
case-insensitive MySQL collations and exact PostgreSQL/SQLite. Old input keeps what the user
originally typed. It works on `String`, `Newtype` around `String`, and `Option`, `Sometimes`,
`Box`, `Vec`, set, and map fields holding strings, across `Valid<T>`, `ValidRequest<T>`,
`request.parse()`, `request.json()`, and `Query<T>`. For a transform that applies to every
request regardless of the struct, use the `transform_input` middleware.

## Stopping early

`bail` stops a field at its first failure. Use it with list rules so a too-long list fails
before per-item queries run:

```rust
#[validate(bail, max_items(20), each(exists(Tag::id)))]
tag_ids: Vec<i64>,
```

`bail` stops only its own field; other fields keep validating. When a presence rule such as
`required` fails, Laravel skips the rest of that field's rules even without `bail`.

## Validation responses

| Request kind | Result |
|---|---|
| Browser form on a `web` route | Redirect back with errors + old input in the session |
| Inertia form | Same redirect; errors arrive in the `errors` prop |
| JSON client or `api` route | `422` with `{"message": "...", "errors": {"field": ["..."]}}` |
| Browser, no session | `422` error page |

The JSON `message` holds the first error plus a count of the rest:

```json
{
    "message": "The title field is required. (and 1 more error)",
    "errors": {
        "title": ["The title field is required."],
        "author.name": ["The author.name field is required."]
    }
}
```

Nested field keys use dots (`author.name`). Old input never includes uploaded files or
`password`, `password_confirmation`, `current_password`, or any `Password` field — the user
re-enters those. Use `dont_flash` to keep other fields out of the session.

In MiniJinja templates use `error('title')` and `old('title', '')` (default as second
argument), and `errors.title` for all of a field's messages, or loop `errors|items`. In a
handler, `request.old::<String>("title")` returns the submitted value as the type you name,
accepting dotted paths and returning `None` when the field wasn't submitted or isn't that type.

## Pages with several forms

Name each form on its input type so two forms sharing a field (`email`) keep their errors apart:

```rust
#[laravel::input]
#[validate(anyone, form = "login")]
pub struct Login {
    #[validate(required, email)]
    email: String,
    #[validate(required)]
    password: Password,
}
```

- Inertia receives the errors under the name (`errors.login.email`); pass `errorBag="login"` to
  `<Form>` so its `errors` render prop is scoped automatically.
- MiniJinja: `error("email", form="login")`. The `errors` map only holds unnamed forms; named
  forms live in `form_errors`, so `form_errors.login` lists that form's errors and
  `form_errors.login.email` one field's messages.
- Errors your handler returns after validation (including `invalid!`) are scoped to the same
  form automatically. To target another, call `errors.for_form("register")`.
- When several forms submit the *same* input type (a reply form under each comment), name each
  with a hidden `_form` field (`<input type="hidden" name="_form" value="reply-7">`). A `_form`
  field wins over a `#[validate(form = "..")]` name.

## Authorization and rules from the request

`ValidatesRequest` has two functions: `authorize` decides who may submit the type, and `rules`
adds rules that depend on the request. `Valid<T>` runs both before your handler.

```rust
use laravel::validation::{Rule, Rules, ValidatesRequest};

#[laravel::input]
pub struct UpdateTeam {
    #[validate(required, max_length(255))]
    name: String,
}

impl ValidatesRequest for UpdateTeam {
    async fn authorize(request: &Request) -> laravel::Result<bool> {
        Ok(request.user::<User>().await?.is_some_and(|user| user.is_admin))
    }

    async fn rules(&self, request: &Request, rules: Rules) -> laravel::Result<Rules> {
        let premium = request.user::<User>().await?.is_some_and(|user| user.is_premium);

        Ok(rules.field("name", [Rule::max_length(if premium { 255 } else { 50 })]))
    }
}
```

`authorize` is required and `rules` is optional. When you write `rules`, its `rules` argument
already holds the struct's declared rules, and `rules.field(..)` **adds** to a field rather than
replacing them. Only the struct your handler validates needs `ValidatesRequest` — nested structs
and list items always use their own declared rules.

`authorize` runs before validation. Returning `false` fails with `403` and "This action is
unauthorized." without validating. To explain, abort with your own message instead:
`laravel::abort!(403, "Only team admins can rename a team.");`. Note that a guest gets `403`
from `authorize`, not a login redirect — attach the `Authenticate` middleware if guests should
be sent to log in.

`#[validate(anyone)]` and `#[validate(authenticated)]` cover the two common cases; a guest on an
`authenticated` type gets the `Authenticate` middleware's response (login redirect, or `401` for
JSON). A type that also needs dynamic rules does **not** need a hand-written `ValidatesRequest`:
write an inherent `rules` method and name it in the attribute alongside the authorization —
`#[validate(authenticated, rules = Self::rules)]` (works with `anyone` or `authorize(...)` too):

```rust
use laravel::validation::{Rule, Rules};

#[laravel::input]
#[validate(authenticated, rules = Self::rules)]
pub struct StoreOrder {
    #[validate(required, min_value(1))]
    quantity: u32,
}

impl StoreOrder {
    async fn rules(&self, request: &Request, rules: Rules) -> laravel::Result<Rules> {
        let product: Product = request.model("product").await?;
        // add rules that depend on the product's stock...
        Ok(rules)
    }
}
```

To delegate to a policy, name the policy method and pass `route(...)` for each record the method
takes:

```rust
#[validate(authorize(PostPolicy::update, route("post")))]
pub struct UpdatePost { /* .. */ }
```

When the parameter name matches the model's name in snake case (`{post}` for `Post`) you may omit
it: `#[validate(authorize(PostPolicy::update, route))]`. A denial gets the policy's response,
typically a `403`. For a method without a record, leave out the arguments
(`authorize(PostPolicy::create)`).

To add a rule that needs a record the URL names, call `request.model("product")` in `rules` — a
missing record gives `404`, and the model is found once per request so the handler may also take
it as an argument. `request.bound()` is the shorthand that derives the parameter from the type's
snake_case name: `let product: Product = request.bound().await?;`. For a non-model parameter use
`request.route_as::<i64>("team")?`. Because the input is decoded before `rules` runs, you may
inspect `self` to choose rules.

## Live validation with Precognition

Laravel Precognition lets Inertia validate fields on the fly as a user fills out a form, using
the same rules as the real submission. Call `precognitive()` on the route (or group):

```rust
route.post("/posts", posts::store).precognitive();
```

When the frontend sends a live validation request (the `Precognition: true` header), Laravel
matches the route, runs all its middleware, resolves `Valid<T>`, runs authorization and the
rules for the requested fields, then stops **before** calling the handler. Passing fields get
`204 No Content`; failing fields get `422` JSON with only those fields' errors. Handler side
effects and manual `request.validate()` calls never run.

Inertia's `useForm` supports it directly: `form.validate("title")` sends the current values with
`Precognition-Validate-Only: title`. Use `POST`, `PUT`, or `PATCH` routes. Remember the `rules`
function still runs during a live check, so `self` may hold defaults for fields not yet filled.

File uploads: Inertia omits file inputs from live validation by default. Declare the field
`Option<UploadedFile>` and add `Rule::required()` only when `!request.is_precognitive()`; call
`form.validateFiles()` on the frontend to check files live.

Middleware side effects: in route middleware check `request.is_precognitive()` before recording
activity; in global middleware (before routing matches) check
`request.is_attempting_precognition()`, which only sees the header.

Testing:

```rust
app.post("/posts")
    .precognitive()
    .header("Precognition-Validate-Only", "title")
    .json(json!({ "title": "A day in Kyoto", "body": "" }))
    .await
    .assert_successful_precognition();   // 204 + Precognition headers, handler did not run

app.post("/posts")
    .precognitive()
    .header("Precognition-Validate-Only", "title")
    .json(json!({ "title": "", "body": "" }))
    .await
    .assert_status(422)
    .assert_invalid(&["title"])
    .assert_valid(&["body"]);
```

## Validating in a handler

```rust
let form: StorePost = request.validate().await?;   // redirect+errors, or 422 JSON
```

To own the failure, match `ValidationError::Invalid(errors)` (render a fragment with
`.with_errors(errors).with_input(&request)`) or `ValidationError::Failed(error)` (return it
with `?`). `Invalid` holds field errors; `Failed` holds an error that stopped validation, such
as a database outage inside `unique`.

Business checks that rules can't express go after validation, reporting with
`invalid!(field => "message")` — the user gets the same redirect/`422` as a failed rule:

```rust
if taken {
    invalid!(starts_on => "The room is already booked for some of those dates.");
}
```

`invalid!` accepts dotted paths as a quoted literal (`"items.0.quantity"`) or a string
expression (`format!("members.{index}.user_id")`), and a list of messages per field:

```rust
invalid!(
    password => ["The password is too common.", "The password appeared in a data breach."],
    "items.0.quantity" => "Only 3 are left in stock.",
    format!("members.{index}.user_id") => "This user is already a member.",
);
```

To collect errors as you go, build an `InvalidInput` and `add(field, message)` for each problem,
then `return Err(errors.into())` (or `errors.is_empty()` to check first):

```rust
use laravel::validation::InvalidInput;

let mut errors = InvalidInput::new();

for (index, item) in order.items.iter().enumerate() {
    let product = Product::find_or_fail(item.product_id).await?;

    if i64::from(item.quantity) > product.stock {
        errors.add(
            format!("items.{index}.quantity"),
            format!("Only {} are left in stock.", product.stock),
        );
    }
}

if !errors.is_empty() {
    return Err(errors.into());
}
```

To send the user elsewhere, redirect with the errors yourself:
`Ok(redirect!(cart::show).with_errors(errors))`.

## Validating outside a request

Derive `Validate` to declare rules on a struct you build yourself (a CSV row, a console
command), then call `validate()`:

```rust
use laravel::validation::{Validate, ValidationError};

#[derive(Validate)]
struct ImportedPost {
    #[validate(required, max_length(255))]
    title: String,
    #[validate(required)]
    body: String,
}

match post.validate().await {
    Ok(()) => { /* store it */ }
    Err(ValidationError::Invalid(errors)) => {
        for (field, messages) in errors.errors() {
            for message in messages {
                println!("{field}: {message}");
            }
        }
    }
    Err(ValidationError::Failed(error)) => return Err(error),
}
```

Inside a handler returning `laravel::Result`, `post.validate().await?` propagates directly and
Laravel turns `Invalid` into a `422` JSON response or a redirect back with errors. Derive `Fill`
alongside with `#[fills(Post)]` to pass the validated struct straight to `create!`/`update!`.

## Filters that ignore bad values

A bookmarked list URL may carry a filter that is no longer valid, and redirecting back helps
nobody. Mark the struct `#[laravel::query]` and extract it with `Query<T>`: every field with a
fallback (`Option<T>`, `#[default]`, or `#[default = value]`) is **lenient** — a blank,
undecodable, or rule-failing value is dropped in favour of the fallback while the rest survive:

```rust
#[laravel::query]
#[derive(Serialize)]
pub struct IssueFilters {
    priority: Option<Priority>,
    assignee: Option<i64>,
    #[default]
    #[validate(max_length(100))]
    q: String,
    #[default = 1]
    #[validate(min_value(1))]
    page: u32,
    #[default]
    labels: Vec<i64>,
}

pub async fn index(Query(filters): Query<IssueFilters>) -> Page { /* .. */ }
```

`/issues?priority=bogus&assignee=7&page=0` reaches the handler with `priority` as `None`,
`assignee` as `Some(7)`, and `page` as `1`. Fields without `Option` or `#[default]` stay
required and respond with `400 Bad Request`.

## Rules reference

Each table shows rules as written in `#[validate(...)]`. In code, every rule has a `Rule`
constructor with the same name, taking several values as an array:

```rust
rules
    .field("title", [Rule::required(), Rule::max_length(100)])
    .field("status", [Rule::required(), Rule::one_of(["draft", "published"])])
```

Most rules skip missing fields and blank strings. Add `required` to a field that must have a
value.

### Text and choices

| Attribute | Passes when the value is |
|---|---|
| `string` | Text. `String` fields have this rule already |
| `min_length(3)` | Text of at least 3 characters |
| `max_length(255)` | Text of at most 255 characters |
| `one_of(["draft", "published"])` | One of the choices (an array of choices since 0.4.0; enum variants allowed) |
| `not_one_of(["admin", "root"])` | None of the choices |
| `confirmed` | The same as the `<name>_confirmation` field |
| `same(email)` | The same as another field |
| `different(username)` | Different from another field |
| `alpha` | Letters only, from any language (like `José`) |
| `alpha_num` | Letters from any language, and numbers |
| `alpha_dash` | Letters from any language, numbers, dashes, underscores |
| `ascii` | ASCII characters only. Add to `alpha_dash` for `jane_doe` |
| `lowercase` | Already lowercase |
| `uppercase` | Already uppercase |
| `starts_with("+1", "+44")` | Starts with one of the prefixes |
| `ends_with(".jpg", ".png")` | Ends with one of the suffixes |
| `doesnt_start_with("_")` | Starts with none of the prefixes |
| `doesnt_end_with(".exe")` | Ends with none of the suffixes |
| `digits(4)` | Exactly 4 digits |
| `digits_between(4, 6)` | Between 4 and 6 digits |
| `min_digits(4)` | At least 4 digits |
| `max_digits(6)` | At most 6 digits |

Lengths count characters, not bytes, and limits are inclusive.

### Numbers

| Attribute | Passes when the value is |
|---|---|
| `min_value(1)` | At least 1 |
| `max_value(100)` | At most 100 |
| `between(0.0, 5.0)` | From 0 to 5, inclusive |
| `gt(minimum)` | Greater than another field |
| `gte(minimum)` | Greater than or equal to another field |
| `lt(price)` | Less than another field |
| `lte(price)` | Less than or equal to another field |
| `decimal(2)` | A number with exactly 2 decimal places |
| `decimal(2, 4)` | A number with 2 to 4 decimal places |
| `multiple_of(12)` | A multiple of 12 |

These accept numbers sent as text (`"12.50"`). `gt`/`gte`/`lt`/`lte` always name another field,
and a comparison fails when that field is missing — add `required` to it if clients must send
it. `decimal` counts the places the user wrote: with `decimal(2)`, `"12.50"` passes and `"12"`,
`"12.5"`, `"12.500"` fail. For money use `Decimal` with `decimal(2), min_value(0)`.

### Dates and times

| Attribute | Passes when the value is |
|---|---|
| `date` | A real calendar date (`2024-02-29`) |
| `datetime` | A timestamp with a UTC offset (`2024-02-29T09:30:00Z`) |
| `date_format("%d/%m/%Y")` | Text in one of the formats |
| `timezone` | A time zone name (for example, `America/Chicago`) |
| `after(starts_on)` | After another field's date or time |
| `after_or_equal(starts_on)` | On or after another field's date or time |
| `before(ends_on)` | Before another field's date or time |
| `before_or_equal(ends_on)` | On or before another field's date or time |
| `date_equals(starts_on)` | The same as another field's date or time |
| `after_today` | A date after today |
| `today_or_after` | Today or a later date |
| `before_today` | A date before today |
| `today_or_before` | Today or an earlier date |

A `civil::Date` field checks `date` on its own; a `Timestamp` field checks `datetime`. Dates
compare against today in UTC. `after` compares the moments two timestamps describe, not the
clock times as written. `<input type="datetime-local">` has no offset, so validate it with
`date_format("%Y-%m-%dT%H:%M")` and pick the zone in your handler. `date_format` takes a
strftime format and rejects a real date written differently (`%d/%m/%Y` rejects `1/02/2024`);
since the text isn't standard, declare the field `String` and parse it afterwards
(`Date::strptime("%d/%m/%Y", &form.birthday)?`). Since 0.6.0 the date comparison rules (`after`,
`today_or_after`, and the rest) read a field in its own `date_format`, so you may compare dates
that arrive in another format too:

```rust
#[laravel::input]
pub struct StoreBooking {
    #[validate(required, date_format("%d/%m/%Y"))]
    starts_on: String,
    #[validate(required, date_format("%d/%m/%Y"), after(starts_on))]
    ends_on: String,
}
```

`timezone` takes an IANA name on a `String` field, which you pass to
`laravel::now().in_tz(..)`.

### Formats

| Attribute | Passes when the value is |
|---|---|
| `email` | An email address |
| `url` | An `http` or `https` URL |
| `url("https", "wss")` | A URL with one of the schemes |
| `uuid` | A UUID in its hyphenated form |
| `uuid(7)` | A UUID of version 7 |
| `ulid` | A ULID |
| `ip` | An IPv4 or IPv6 address |
| `ipv4` | An IPv4 address |
| `ipv6` | An IPv6 address |
| `mac_address` | A MAC address |
| `hex_color` | A color like `#1e90ff` |
| `json` | JSON text |
| `base64` | Padded Base64 text |
| `regex(r"\A[A-Z]{3}\z")` | Text that matches the pattern |
| `not_regex(r"(?i)admin")` | Text that doesn't match the pattern |

Prefer typed fields (`IpAddr`, `Uuid`, `Ulid`) over the `ip`/`uuid`/`ulid` rules — the type
checks the format and you receive the parsed value; use the rules on `String` fields or when you
need a version (`uuid(7)`). Patterns use Rust regex syntax without `/` delimiters, match
anywhere in the text (anchor with `\A`…`\z`), and have no look-around or backreferences.

### Presence and acceptance

| Attribute | Passes when the field is |
|---|---|
| `required` | Present and not empty. `0` and `false` pass |
| `filled` | Not empty, if it's present |
| `present` | Present, even if empty |
| `missing` | Absent. Even a `null` fails |
| `prohibited` | Absent or empty |
| `accepted` | `"yes"`, `"on"`, `"1"`, `1`, `true`, or `"true"` |
| `declined` | `"no"`, `"off"`, `"0"`, `0`, `false`, or `"false"` |

An empty value is `null`, blank text, or an empty list. These check missing/empty fields, unlike
other rules, and a failure skips the field's later rules — `prohibited` excepted, so a
prohibited field that is also malformed reports both errors.

### Database records

```rust
#[validate(required, max_length(255), unique(Post::slug))]
#[validate(required, exists(Category::id))]
#[validate(required, email, unique(User::email, ignore = user))]
#[validate(required, unique(Team::name, ignore = route("team")))]
#[validate(required, unique(Team::name, ignore = route))]   // {team} inferred from Team
#[validate(required, exists(Category::id, filter = Category::archived_at.is_null()))]
#[validate(required, exists(Label::id, filter = Label::project_id.eq(route::<Project>("project"))))]
```

The rules query the model's table on the model's connection. Without a model, pass table then
column: `exists("categories","id")`; `unique("posts")` on `slug` checks `posts.slug`, and a table
name always queries the default connection. Each rule checks one value, so use
`each(exists(..))` for a list (one query per item — bound it with `max_items` and `bail`).

Comparison follows the column's collation: a case-insensitive MySQL column matches
`Taylor@example.com`, while PostgreSQL and SQLite compare exactly. Add `#[transform(lowercase)]`
on email fields. `ignore = user` needs a session or request guard; `ignore = route("team")`
finds the record as a `team: Team` argument would, so it also works on slug routes. When the ID
comes from elsewhere, use `Rule::unique(..).ignore(id)` in a `rules` function or check it in the
handler with `invalid!`.

`filter` takes a query-builder condition; combine with `&`, `|`, `!`, and use
`col("archived_at").is_null()` for a table name. `route::<Project>("project")` compares a column
with a bound model's key — when the route parameter matches the model's snake_case name you may
write `route::<Project>()` — so a label from another project fails with "The selected
label_ids.0 is invalid."

`Rule::unique` and `Rule::exists` return builders that chain `.ignore(..)` and `.filter(..)`. A
builder's type differs from other rules, so combine it in a **tuple**, not an array.

### Passwords

`password` applies your app's default rules (8 characters minimum). Configure once:

```rust
Application::configure()
    .with_services(|app| {
        app.instance(PasswordRule::min(8).letters().mixed_case().numbers());
    })
```

| Method | Requires |
|---|---|
| `PasswordRule::min(8)` | At least 8 characters |
| `max(64)` | At most 64 characters |
| `letters()` | At least one letter |
| `mixed_case()` | At least one uppercase and one lowercase letter |
| `numbers()` | At least one number |
| `symbols()` | At least one symbol, such as punctuation or a space |

A single form may override the defaults inline:
`#[validate(required, password(min = 12, symbols), confirmed)]`.

`current_password` checks the field against the logged-in user's password, failing with "The
password is incorrect." for a wrong password and for a guest. Like `ignore = user` it reads the
user from the session or a request guard. Declare password fields as `laravel::hash::Password`.

### Files

```rust
use laravel::http::UploadedFile;

#[validate(required, image, max_kilobytes(2048))]
avatar: UploadedFile,
#[validate(mimes("pdf"), max_kilobytes(10240))]
resume: Option<UploadedFile>,
```

| Attribute | Passes when the field is |
|---|---|
| `file` | An uploaded file |
| `image` | A JPEG, PNG, GIF, BMP, or WebP image |
| `mimes("pdf", "video/*")` | A file of one of these types, by extension or MIME type |
| `extensions("csv")` | A file whose name has one of these extensions |
| `min_kilobytes(10)` | A file of at least 10 kilobytes |
| `max_kilobytes(2048)` | A file of at most 2,048 kilobytes |

Use `Option<UploadedFile>` for an optional file and `Vec<UploadedFile>` for
`<input type="file" multiple>`; `min_items`/`max_items` bound the list. `image` and `mimes`
check contents, not the name — a renamed text file fails, and SVG fails `image` because it can
carry scripts. CSV has no identifying content, so use `extensions`, which only looks at the end
of the name. Keep `LimitUploads` above your largest `max_kilobytes`.

## Conditional rules

Declare such fields as `Option` so they may be absent when their condition doesn't apply:

```rust
#[laravel::input]
pub struct StoreShipment {
    #[validate(required, one_of(["ship", "pickup"]))]
    delivery: String,
    #[validate(required_if(delivery, "ship"))]
    address: Option<String>,
    #[validate(prohibited_if(delivery, "ship"))]
    pickup_notes: Option<String>,
}
```

Since 0.4.0 an array, vector, or slice passed to a conditional rule matches **any** value in it:
`required_if(status, [Status::Shipped, Status::Delivered])` (enum variants work directly). To
compare a field that is itself an array against a whole array, pass JSON:
`required_if(ids, json!([1, 2]))`. `prohibited_unless(status, ["shipped", "delivered"])`
likewise accepts an array.

| Attribute | The field is required, or must be empty |
|---|---|
| `required_if(delivery, "ship")` | Required when `delivery` is `ship` |
| `required_unless(delivery, "pickup")` | Required unless `delivery` is `pickup` |
| `required_with(phone, email)` | Required when any of the fields isn't empty |
| `required_with_all(phone, email)` | Required when none of the fields is empty |
| `required_without(phone, email)` | Required when any of the fields is empty |
| `required_without_all(phone, email)` | Required when all of the fields are empty |
| `required_if_accepted(terms)` | Required when the field is accepted |
| `required_if_declined(terms)` | Required when the field is declined |
| `prohibited_if(delivery, "pickup")` | Empty when `delivery` is `pickup` |
| `prohibited_unless(delivery, "ship")` | Empty unless `delivery` is `ship` |
| `prohibited_if_accepted(terms)` | Empty when the field is accepted |
| `prohibited_if_declined(terms)` | Empty when the field is declined |
| `prohibits(phone, email)` | The other fields must be empty when this one isn't |
| `accepted_if(delivery, "ship")` | Accepted when `delivery` is `ship` |
| `declined_if(delivery, "ship")` | Declined when `delivery` is `ship` |

To check whether a field was submitted regardless of value, use `present_if`, `present_unless`,
`present_with`, `present_with_all`, `missing_if`, `missing_unless`, `missing_with`, or
`missing_with_all`.

The named field belongs to the same struct as the rule, so each item of a list of addresses
checks its own country. Reach into a nested struct with a dot path
(`required_if(shipping.country, "US")`). Field references are Rust names, compile-checked
segment by segment, and resolve to the Serde-renamed input name — but rules added in a `rules`
function work on raw input, so they name fields as the request sends them (`"phoneNumber"`).

The compared value must match exactly, so `required_if(country, "US")` doesn't apply to `"us"`.
Booleans and numbers are forgiving: `required_if(enabled, true)` applies to a JSON `true` and a
form's `"on"`, and `required_if(count, 2)` matches `2` and `"2"`.

## Nested objects and maps

Declare a nested `#[laravel::input]` struct as a field type; its own rules run, and errors are
reported under `shipping.city`. Only the outer struct needs `anyone`/`authenticated`, because
the nested struct is only checked as part of it. A JSON object (`{"shipping": {"city": ..}}`) and
bracketed form names (`shipping[city]`) read into the same shape.

To restrict the keys of a map, use `allowed_keys` and `required_keys`:

```rust
#[validate(allowed_keys("name", "email"), required_keys("email"))]
contact: HashMap<String, Option<String>>,
```

`required_keys` demands the key's presence even when its value is `null`. A `HashMap`/`BTreeMap`
whose values are a `#[laravel::input]` struct validates every entry with that struct's rules, and
`each(..)` applies rules to each value of a map of strings, numbers, or files. A value's errors
are reported under its key (`titles.fr`).

## Lists

A `Vec` field of a `#[laravel::input]` struct validates every item with that struct's rules; for
lists of text or numbers put the item rules in `each(..)`:

```rust
#[validate(required, max_items(50))]
items: Vec<OrderItem>,
#[validate(max_items(10), distinct, each(required, max_length(50)))]
tags: Vec<String>,
```

Rules outside `each(..)` apply to the list itself, so `required` rejects an empty list. Errors use
dot notation with the item's position: `items.2.quantity`, `tags.3`. Forms submit brackets
(`tags[]=rust`, `items[0][quantity]=2`); JSON clients send arrays.

| Attribute | Passes when the list |
|---|---|
| `min_items(1)` | Has at least 1 item |
| `max_items(10)` | Has at most 10 items |
| `distinct` | Has no duplicate items |
| `distinct(email)` | Has no two items with the same `email` |
| `contains(["editor", "reviewer"])` | Includes every one of the listed values |
| `doesnt_contain(["admin", "owner"])` | Includes none of the listed values |
| `list` | Has keys `0`, `1`, `2`, and so on, in order |

`Option<Vec<T>>` accepts a missing list, and `Vec<Option<T>>` accepts `null` items. `contains`,
`doesnt_contain`, and `distinct` compare text case-sensitively and untyped JSON values strictly,
while on numeric or boolean collections they compare decoded values so `"1"` and `1` match.
When a list exceeds `max_items`, Laravel skips `exists` and `unique` checks for all its items
(even when the limit is added with a dotted field name or Precognition selects only some items).

Sometimes only one field of each item must be different. For example, when a form invites several
people to a team, two invitees may share a name, but each needs their own email address. `distinct`
on its own compares whole items, so it wouldn't catch two invitees who share an address but have
different names. Name the field inside `distinct` to compare only that field:

```rust
#[laravel::input]
pub struct StoreInvites {
    #[validate(required, max_items(50), distinct(email))]
    invitees: Vec<Invitee>,
}

#[laravel::input]
pub struct Invitee {
    #[validate(required, max_length(255))]
    name: String,
    #[validate(required, email)]
    email: String,
}
```

If the first and third invitees have the same address, Laravel adds an error to both
`invitees.0.email` and `invitees.2.email`, so your page can mark each one. `distinct(email)` skips
items that leave the field blank. To check a second field on its own, add another rule, as in
`distinct(email), distinct(phone)`. On a single-value field, `#[validate(distinct)]` is a compile
error since 0.6.0 — `distinct` needs a list.

## Custom messages and labels

```rust
#[validate(
    required.message("Please enter your :attribute."),
    email,
    label = "email address",
)]
email: String,
```

A missing email reads "Please enter your email address."; an invalid one reads "The email
address field must be a valid email address." Labels change the message, not the field's key in
`errors`. A rule that mentions another field uses that field's label too. Since 0.5.0 these
messages and labels are translated through `lang/<locale>.json` — add the English template and
the label as keys (see `references/localization.md`).

For a list, put whole-list rules (like `distinct`) on the field and item rules inside `each(..)`,
and chain `.label(..)` onto `each(..)` to name the items:

```rust
#[validate(
    max_items(10).message("Choose at most :max tags."),
    distinct.message("Choose a different name for each tag."),
    each(
        required.message("Tag #:position can't be blank."),
        max_length(50).message(":Attribute #:position must be at most :max characters."),
    )
    .label("tag"),
)]
tags: Vec<String>,
```

| Placeholder | Value |
|---|---|
| `:attribute` | The field's label, or its name in words (`last_name` → "last name") |
| `:Attribute`, `:ATTRIBUTE` | The same name capitalized, or in capitals |
| `:min`, `:max`, `:digits` | The rule's limits or digit count |
| `:other`, `:date` | The label of the field a rule compares with |
| `:value`, `:values` | The value or values a rule compares with |
| `:format` | The formats of `date_format` |
| `:index`, `:position` | The item's index from 0, or its position from 1 |

A field's type checks its value too, even without a rule. Replace that message with
`invalid = ".."` (or `.invalid(..)` on `each(..)`); it only replaces the type-mismatch message,
so declared rules keep their own.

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

No registration: a custom rule is any Rust expression (`Slug`, `my_package::Slug`,
`Slug::new().max_length(50)`). In code, wrap with `Rule::custom(Slug)`.

`Field` exposes:

- `value` — the submitted `InputValue`, or `None` when missing. It holds text, numbers,
  booleans, arrays, objects, and files, so `value.as_file()` and `value.as_str()` both work.
- `name` — the field's path (`items.7.slug`).
- `get("other")` — another field of the same struct, or `None` when not sent. In a list or map of
  addresses, `get("country")` reads the same address's country; use dots for nested objects.
- `input` — the whole request's input, for fields outside the current object.

`get` and `input` name fields as the request sends them (`"shippingCountry"` under
`rename_all = "camelCase"`) and return `InputValue`. To compare several values in an object,
`field.value` offers `deserialize::<T>()` to read the object as a Serde struct (numbers sent as
text from a form decode too). Return `Ok(())` or `Err(field.reject(message))`. Rejection messages fill `:attribute`, `:Attribute`, `:ATTRIBUTE`,
`:index`, and `:position`; add your own placeholders with a `Message`:

```rust
use laravel::validation::Message;

return Err(field.reject(
    Message::new("The :attribute doesn't match the format for :country.")
        .with("country", country),
));
```

Chain `.message(..)` on a custom rule to replace its message for one field; the replacement may
use your placeholders. Like most built-in rules, a custom rule skips missing fields, blank
strings, and `null` on nullable fields — return `true` from `implicit` to check those too.

### Asynchronous checks

Rules are async, so one may query the database or call an HTTP service and propagate its own
errors with `?`:

```rust
impl ValidationRule for AllowedEmailDomain {
    async fn validate(&self, field: &Field<'_>) -> Result<(), RuleError> {
        let Some((_, domain)) = field.value.and_then(|value| value.as_str()?.rsplit_once('@')) else {
            return Ok(());
        };

        let blocked = BlockedDomain::query()
            .filter(BlockedDomain::domain.eq(domain.to_lowercase()))
            .exists()
            .await?;

        if blocked {
            return Err(field.reject("The :attribute uses a domain we don't accept."));
        }

        Ok(())
    }
}

#[validate(bail, required, email, AllowedEmailDomain)]
email: String,
```

Put cheap rules first and add `bail` so invalid input never reaches the query. An error returned
with `?` (a database outage) stops validation and reaches your error handler instead of becoming
a field error.

## Testing

The test client's assertions read errors from a JSON response or from the session after a
redirect:

```rust
app.post("/posts")
    .json(json!({ "title": "", "body": "Hello, world." }))
    .await
    .assert_status(422)
    .assert_invalid(&["title"])
    .assert_invalid_messages(&[("title", "required")])
    .assert_valid(&["body"]);
```

`assert_invalid_messages` checks that each field has an error containing the text, and
`assert_valid(&[])` checks that there were no errors at all. For a page with several forms, check
a named form with `assert_invalid_in("login", &["email"])`.

A browser form that fails goes back to the page it came from, so send the request `from` that
page and check the redirect, the errors, and the flashed input:

```rust
app.post("/posts")
    .from("/posts/create")
    .form([("title", ""), ("body", "Hello, world.")])
    .await
    .assert_redirect_back_with_errors(&["title"])
    .assert_session_has_input("body", "Hello, world.");
```

Guides: <https://laravel.com/rust/docs/validation>
