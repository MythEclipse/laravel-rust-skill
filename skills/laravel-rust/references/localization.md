> Verified against the laravel-rust 0.7.0 crate docs (`docs/localization.md`, `docs/validation.md`, `docs/mail.md`, `docs/packages.md`) and https://laravel.com/rust/docs on 2026-12-29 — new in 0.5.0; re-verify before relying on signatures if the project pins a different 0.7.x.

# Localization

Official guide: `localization` (new in 0.5.0).

Translation strings live in JSON files under `lang/` (`lang/es.json`, `lang/fr.json`,
`lang/pt_BR.json`). The key is the English text as written; the value is the translation, so an
untranslated string still reads as English. A new app ships no `lang/` directory — create it or
run `laravel lang:publish <locale>`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Concatenating translated fragments (`get("Hello") + name`). ✅ One key with a `:name` placeholder: `lang::get!("Welcome back, :name!", name = user.name)`.
- ❌ Hard-coding `"1 comment"` / `"5 comments"` with an `if`. ✅ `lang::choice!(count, ":count comment", ":count comments")` and per-language plural objects in the JSON file.
- ❌ Calling `lang::get!` in the handler that queues a mail/notification for a recipient in another language. ✅ Translate inside `Mailable::build` / the template / `to_mail`, and set the locale with `.locale("es")` or `Address::with_locale`.
- ❌ Setting the locale once at startup for a multi-language site. ✅ Call `lang::set_locale(request.preferred_locale())` in middleware — the locale is per-request and concurrent requests never interfere.
- ❌ Using the request locale for emails that must go out in a specific language. ✅ `.locale("es")` on `mail::to(..)` / `notification::to(..)`, or store it on the user's `Address` with `with_locale`.
- ❌ Hand-writing built-in validation messages to translate them. ✅ `laravel lang:publish <locale>` fills every built-in template with empty values, then translate.
- ❌ Expecting translated validation field names automatically. ✅ Add the English label (`"email address"`) as its own key in the JSON file — the template and the label are translated separately before `:attribute` is filled.
- ❌ Editing a JSON file and not restarting. ✅ Translation files load at startup; an invalid file fails startup naming the file. Restart after editing.
- ❌ Deploying only the binary to your own server. ✅ The app reads `lang/` from disk, not from the binary — put the `lang` directory next to the binary (a missing one still starts, in English). Package files, by contrast, are embedded with `laravel::embed!`.
- ❌ Translating inside `#[mail(subject = "..")]` by hand. ✅ The subject is translated automatically — add the exact subject string (with `{placeholders}`) to the JSON file.
- ❌ Shipping package translations with `include_str!`. ✅ `app.translations(laravel::embed!("lang"))` in the package service provider; the app's own file wins on the same key.
- ❌ Forgetting `APP_FALLBACK_LOCALE` when a locale file is partial. ✅ Set it; missing/empty entries fall back to the language without region (`pt_BR` → `pt`) and then to `APP_FALLBACK_LOCALE`, then English.
- ❌ Translating for `zh_TW`/`zh_HK` in `lang/zh.json`. ✅ Since 0.6.0 `zh` is Simplified Chinese and those visitors no longer read it; add `lang/zh_Hant.json`.

## Configuration

```ini
APP_LOCALE=en
APP_FALLBACK_LOCALE=en
```

`laravel::config::app::App` carries `locale` and `fallback_locale` (new fields in 0.5.0).

Lookup order for a missing/empty translation: current locale → language without region → fallback
locale → English text as written.

## Writing translations

```json
{
    "Dashboard": "Tablero",
    "Welcome back, :name!": "¡Bienvenido de nuevo, :name!",
    "Your order has shipped.": "Tu pedido ha sido enviado."
}
```

Use the exact English string (including placeholders and punctuation) as the key. Files are
loaded at startup — restart the server after editing; an invalid JSON file fails startup and
names the file.

Your application reads these files from disk, because they aren't compiled into its binary. When
you deploy to your own servers, put the `lang` directory next to the binary. If the directory is
missing, your application still starts, but it shows your text in English.

## Translating text

```rust
use laravel::lang;
use laravel::prelude::*;

pub async fn update(session: Session) -> Redirect {
    // Save the profile...

    session.flash("status", lang::get!("Your profile has been saved."));

    Redirect::to("/profile")
}
```

### Placeholders

Pass each placeholder's value as a named argument:

```rust
let greeting = lang::get!("Welcome back, :name!", name = user.name);
```

Capitalization: `:Name` capitalizes the first letter, `:NAME` uppercases the whole value.

```rust
let greeting = lang::get!("Welcome, :Name!", name = "taylor"); // "Welcome, Taylor!"
let shout = lang::get!("Welcome, :NAME!", name = "taylor");    // "Welcome, TAYLOR!"
```

Translations may reorder placeholders:

```json
{ ":count items in :folder": "En :folder hay :count elementos" }
```

### Plurals

```rust
// "1 comment" or "5 comments"
let comments = lang::choice!(count, ":count comment", ":count comments");

let summary = lang::choice!(
    count,
    ":name left :count comment",
    ":name left :count comments",
    name = user.name,
);
```

`:count` is replaced automatically. In the JSON file key by the English plural string and give an
object of Unicode plural categories (`zero`, `one`, `two`, `few`, `many`, `other`) plus optional
exact-number keys like `=0`:

```json
{
    ":count comments": {
        "=0": "Žádné komentáře",
        "one": ":count komentář",
        "few": ":count komentáře",
        "other": ":count komentářů"
    }
}
```

Always include `other` as the default fallback. Exact-number keys (`"=0": "No comments yet"`) also
work for English in `lang/en.json`.

### In templates

```html
<h1>{{ __("Welcome back, :name!", name=user.name) }}</h1>
<p>{{ trans_choice(count, ":count comment", ":count comments") }}</p>
```

Translated text is escaped like any other template value.

## Choosing the request language

Every request starts in `APP_LOCALE`. `lang::set_locale` applies only to the current request.

Negotiate from `Accept-Language` with `request.preferred_locale()` (matches against `APP_LOCALE`
and the `lang/` files, so `es-MX` matches `lang/es.json`). Put it in middleware
`src/http/middleware/localize.rs`:

```rust
use laravel::http::{Next, Request, Response, middleware};
use laravel::lang;

#[middleware]
pub async fn localize(request: Request, next: Next) -> Response {
    lang::set_locale(request.preferred_locale());

    next.run(request).await
}
```

Append it to the global middleware in `src/app.rs`:

```rust
.with_middleware(|middleware, _| {
    middleware.append(localize);
})
```

Read the current locale (e.g. for `<html lang="..">`) with `lang::locale()`. For a user-chosen
language, call `lang::set_locale(user.locale.clone())` instead.

## Translating Laravel's messages

```shell
laravel lang:publish es
```

Adds every built-in message (validation errors, failed logins, pagination links, password reset
emails) to `lang/es.json` with an empty translation, creating the file if needed. Re-run after
upgrading Laravel — it sorts the file alphabetically and never changes existing translations.

## Validation messages

Built-in validation templates are translated from the same JSON files. Custom messages written in
English with `.message(..)` or a custom rule's `field.reject(..)` are translated by their English
text:

```rust
#[laravel::input]
pub struct StoreUser {
    #[validate(
        required.message("Please enter your :attribute."),
        email,
        label = "email address",
    )]
    email: String,
}
```

```json
{
    "Please enter your :attribute.": "Por favor, ingresa tu :attribute.",
    "email address": "correo electrónico"
}
```

Field labels: `:attribute` is the derived display name (`last_name` → `"last name"`) or the
`label = ".."` value. Translate the label as its own key — template and label are translated
separately before `:attribute` is filled.

## Queued jobs and emails

Emails and notifications are translated into the language of the request that sends them; a job
runs in the language current when it was dispatched. This includes Laravel's own mail (password
reset, email verification).

### Recipient language

```rust
use laravel::{mail, notification};

mail::to(&user)
    .locale("es")
    .queue(OrderShipped { order_id: order.id })
    .await?;

notification::to(&user)
    .locale("es")
    .queue(InvoicePaid { invoice })
    .await?;
```

The locale is preserved when the message is queued and reverted after the mailable/notification is
evaluated. Translate inside `build`, the template, or a notification channel method (`to_mail`,
`to_sms`) — not in the handler that queues it:

```rust
use laravel::lang;
use laravel::mail::{Mailable, Message};

impl Mailable for OrderShipped {
    fn build(&self) -> laravel::Result<Message> {
        Ok(Message::new()
            .subject(lang::get!("Order #:id has shipped", id = self.order_id))
            .text(lang::get!("Your order is on the way.")))
    }
}
```

### User preferred locales

Attach the locale when converting a user into a mail `Address`:

```rust
use laravel::mail::Address;

impl From<&User> for Address {
    fn from(user: &User) -> Self {
        Address::new(&user.email)
            .with_name(&user.name)
            .with_locale(&user.locale)
    }
}
```

Once `with_locale` is set, `mail::to(&user)` uses it automatically. Notifications use the
`mail_address` locale for email; for other channels implement `preferred_locale` on the channel's
recipient trait (e.g. `ReceivesSms`). Multiple recipients each get their own language; a single
email to several recipients uses a preferred language only if every recipient shares it.

### Mail subjects

`#[mail(subject = "...")]` subjects are translated automatically — add the exact string to the
JSON file, including braced placeholders:

```json
{ "Order #{order_id} has shipped": "El pedido #{order_id} ha sido enviado" }
```

A subject built in a method runs in the email's language, so `lang::get!` / `lang::choice!` work
there too.

## Package translations

Ship JSON files in the package's `lang` directory and register them in the service provider so
they are embedded in the binary:

```rust
use laravel::container::Registrar;
use laravel::foundation::ServiceProvider;

pub struct InspireServiceProvider;

impl ServiceProvider for InspireServiceProvider {
    fn register(&self, app: &mut Registrar) {
        app.translations(laravel::embed!("lang"));
    }
}
```

The application's own files win on the same text, so a package's wording can be overridden without
editing the package.

Guides: <https://laravel.com/rust/docs/localization>
