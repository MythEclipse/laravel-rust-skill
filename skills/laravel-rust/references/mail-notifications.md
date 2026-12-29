> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# Mail, notifications, Slack, and SMS

Official guides: `mail`, `notifications`, `slack`, `sms`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Sending mail synchronously in a request handler. ✅ `queue` — the response doesn't wait on the provider and the worker retries.
- ❌ Assuming a bad template fails later. ✅ All three delivery methods render and validate immediately, so errors surface at the call site.
- ❌ Reaching for SMTP. ✅ Laravel ships **no** SMTP transport — use `resend`, `ses`, `log`, `failover`, or write a transport.
- ❌ Hand-rolled channel fan-out per user. ✅ `#[notification]` with `mail`/`sms`/`slack` methods; `notification::to(&user).queue(..)`.
- ❌ Passing user text to `Markdown::raw`. ✅ Every string is escaped by default; `markdown!`, `mention`, `link`, `date` build the safe markup.
- ❌ Counting or splitting SMS yourself. ✅ Telnyx splits and bills per segment (160 GSM chars, 70 with emoji); keep messages short.
- ❌ Storing phone numbers in national format. ✅ E.164 with a leading `+` and country code — national numbers fail validation.
- ❌ Expecting a missing Telnyx key to fail at boot. ✅ It fails on send; only `SMS_SENDER` must resolve at boot.
- ❌ Expecting addresses or subjects in tracing spans. ✅ Mail/SMS spans carry IDs and counts only.
- ❌ A delayed email that must show fresh data. ✅ `queue` fixes the content at dispatch; dispatch your own job that loads and `send`s.
- ❌ `from_bytes` for a large queued attachment. ✅ Store it on a shared disk and attach with `from_storage_disk`.
- ❌ A Resend template email sent through SES. ✅ Other transports ignore Resend options, so it has no body to send.
- ❌ Deciding channels by querying the database in `channels`. ✅ It can't wait or fail — load the data before sending.
- ❌ Skipping `notification::fake()`. ✅ Without it, notification mail and SMS land in the mail and SMS fakes and skew those counts.

## Mail

```rust
use laravel::mail::Mailable;

#[derive(Mailable)]
#[mail(subject = "Order #{order_id} has shipped", view = "mail.shipped")]
pub struct OrderShipped {
    pub order_id: i64,
    pub url: String,
}
```

`#[derive(Mailable)]` renders `resources/views/mail/order-shipped.html` (the struct name in kebab
case) and generates a matching plain-text body automatically. Every field must implement
`Serialize`, and the view reads each field by name (`{{ order.id }}`).

### Writing mailables

Options in `#[mail(..)]`:

| Option | Effect |
|---|---|
| `subject = ".."` | Subject; `{field}` placeholders interpolate struct fields. Omitted, the struct name becomes words (`"Order Shipped"`). Translated automatically when a `lang/` file has the exact string (0.5.0); when the subject depends on a condition or plural, name a method instead: `#[mail(subject = Self::subject)]` |
| `view = ".."` | Overrides the default HTML template path |
| `text = ".."` | A dedicated plain-text view, instead of the generated one. Alone, it sends a plain-text-only email |
| `to`, `cc`, `bcc`, `reply_to` | Set recipients on the field; the field stays available in the template |
| `attach` | Attaches an `Attachment` field **without** passing it to the template |

```rust
#[derive(Mailable)]
#[mail(subject = "Your order has shipped", view = "mail.shipped", text = "mail.shipped-text")]
pub struct OrderShipped {
    pub order: Order,
    pub url: String,
}

#[derive(Mailable)]
pub struct InvoicePaid {
    #[mail(to)]
    pub user: User,
    pub total: String,
    #[mail(attach)]
    pub pdf: Attachment,
}
```

Give a mailable a constructor when it needs computed fields (a route URL, a formatted total). Because
you build it inside the handler or job, `route!`, `laravel::config()`, and the request context are
available:

```rust
impl OrderShipped {
    pub fn new(order: Order) -> laravel::Result<Self> {
        let url = route!(orders::show, &order)?;

        Ok(Self { order, url })
    }
}
```

Building the message by hand is still supported when you need tags, headers, or a body that changes
with its data:

```rust
use laravel::mail::{Mailable, Message};
use laravel::view::{data, view};

impl Mailable for OrderShipped {
    fn build(&self) -> laravel::Result<Message> {
        let url = route!(orders::show, &self.order)?;

        Ok(Message::new()
            .subject(format!("Order #{} has shipped", self.order.id))
            .view(view("mail.order-shipped", data! { order => self.order, url }))
            .tag("category", "shipping"))
    }
}
```

| `Message` method | Sets |
|---|---|
| `from` | The sender, instead of `MAIL_FROM_ADDRESS` |
| `reply_to` | Addresses that replies go to |
| `to`, `cc`, `bcc` | Recipients, added to those the send names |
| `subject` | The subject |
| `view` | The HTML body plus a text body generated from the same view |
| `html`, `text` | The HTML or plain-text body alone, from a `View` or a string |
| `attach` | An attachment |
| `embed` | An inline image |
| `header` | A custom header, like `List-Unsubscribe` |
| `tag` | A name and value the provider stores with the email, for filtering and webhooks |
| `with` | An option for one provider, like a Resend template |

`build` borrows `&self` so the mail fake can retain the mailable for assertions. Pass fields by
reference (`.to(&self.user)`, `.text(&self.summary)`) and clone owned values (`.attach(self.pdf.clone())`
— `Attachment` shares its bytes cheaply).

`Message` itself implements `Mailable`, so a one-off email needs no struct:

```rust
mail::to("ops@example.com")
    .send(Message::new().subject("Import finished").text("The nightly import finished."))
    .await?;
```

### Mail views

Mail views are ordinary views. Extending `laravel::mail.message` wraps your email in the default
responsive layout with a branded header (logo or `APP_NAME` linked to `APP_URL`) and footer; put the
body in the `content` block:

```html
<!-- resources/views/mail/order-shipped.html -->
{% extends "laravel::mail.message" %}
{% import "laravel::mail.components" as mail %}

{% block content %}
    <h1>Your order shipped</h1>
    <p>We've packed up order #{{ order.id }} and handed it to the carrier.</p>

    {% call mail.panel() %}
        <strong>Estimated delivery</strong><br>
        {{ order.eta }}
    {% endcall %}

    {{ mail.button("Track your order", url) }}
{% endblock %}
```

Mail views render without the current request, so they don't receive the session, validation errors,
or `laravel::view::share` data. `MAIL_LOGO_URL` shows a logo — a PNG 64 pixels tall and at most 400
pixels wide, because Gmail and Outlook don't show SVG.

| Component | Shows |
|---|---|
| `mail.button(label, url, color="primary", align="left")` | A link styled as a button: black, or white with a border when `color` is `"secondary"`; `align` also takes `"center"` and `"right"` |
| `{% call mail.panel() %}..{% endcall %}` | A box that sets content apart |
| `{% call mail.table() %}..{% endcall %}` | A wrapper for an HTML `<table>` |
| `{% call mail.subcopy() %}..{% endcall %}` | Fine print below the body; put it in the `subcopy` block |
| `mail.header(name, url, logo=none)` | The header row `laravel::mail.message` shows |
| `{% call mail.footer() %}..{% endcall %}` | The footer row `laravel::mail.message` shows |

`laravel::mail.message` blocks:

| Block | Holds | Default |
|---|---|---|
| `content` | The email's body | Empty |
| `subcopy` | Fine print, like the button's URL | Empty |
| `header` | The header row | `mail.header(app_name, app_url, logo=mail_logo)` |
| `footer` | The footer row | `© {{ app_name }}. All rights reserved.` |
| `head` | Extra tags in `<head>` | Empty |

Every mail view can read `app_name`, `app_url`, and `mail_logo`, from `APP_NAME`, `APP_URL`, and
`MAIL_LOGO_URL`.

**Plain text.** `view` generates a text body by rendering the template with simplified component
markup and converting the HTML to text. During that second render `mail_text` is true, so views can
skip markup that has no place in text: `{% if not mail_text %}<img src=".." alt="">{% endif %}`. To
write the text body yourself, pass a view or string to `text`.

**Customizing the layout.** Extend `laravel::mail.message` in your own base view and override blocks
(`footer`, `head`, …), then extend that base from each mail view. The generated text body uses your
blocks too. CSS in `head` can restyle headings, paragraphs, links, lists, and tables, but can't change
component colours, because some clients ignore `<style>` — components set their styles inline.

**Customizing the components.** Copy the framework view into `resources/views/vendor/laravel/mail/`
keeping the file name, and Laravel uses your copy:

| Framework view | Your copy |
|---|---|
| `laravel::mail.components` | `resources/views/vendor/laravel/mail/components.html` |
| `laravel::mail.message` | `resources/views/vendor/laravel/mail/message.html` |
| `laravel::mail.layout` | `resources/views/vendor/laravel/mail/layout.html` |

A copy of `components.html` replaces every component, so keep the ones you don't change. Inside a
component, `{% if mail_text %}` picks the text render's markup.

**Previewing.** Structs deriving `Mailable` implement `IntoResponse`, so a development route can
return the mailable directly; `Message` and `Email` do too. For a hand-written `Mailable`, pass it to
`mail::render` and return the `Email`. Both render the HTML body, or fall back to the plain-text body
for text-only emails.

```rust
pub async fn preview(order: Order) -> laravel::Result<OrderShipped> {
    OrderShipped::new(order)
}

pub async fn preview(order: Order) -> laravel::Result<Email> {
    mail::render(OrderShipped::new(order)?)
}
```

### Sending

```rust
mail::to(&order.user).queue(OrderShipped::new(order)?).await?;
mail::to(&customer).send(OrderShipped::new(order)?).await?;
mail::send_background(OrderShipped::new(order)?)?;
mail::mailer("ses").to(&customer).send(..).await?;   // non-default mailer
```

| Method | Behaviour |
|---|---|
| `queue` | Renders now, delivers on a worker with retries that survive restarts |
| `send` | Delivers synchronously, waits for the provider |
| `send_background` | In-process task; no retry, doesn't survive a restart, no `.await` |

Sending takes ownership of the mailable; clone to keep using a value. With `#[mail(to)]` on the
mailable, skip `mail::to` and call `mail::queue(mailable)`, `mail::send(..)`, or
`mail::send_background(..)` directly.

`to`/`cc`/`bcc` accept `&str`, `String`, `(email, name)`, `Address`, or a slice/`Vec` of them.
Implement `From<&User> for Address` once to pass users directly (and `Authenticated<User>` too):

```rust
impl From<&User> for Address {
    fn from(user: &User) -> Self {
        Address::new(&user.email).with_name(&user.name)
    }
}

mail::to(&user).cc("sales@example.com").bcc("audit@example.com");
mail::to([("taylor@laravel.com", "Taylor Otwell")]);
```

**Queueing.** Before awaiting, delay the email and choose where its job goes:

```rust
mail::to(&order.user)
    .queue(OrderShipped::new(order)?)
    .delay(10.minutes())
    .on_connection("redis")
    .on_queue("mail")
    .await?;
```

A worker tries each queued email three times: 10 seconds before the second try, a minute before the
third. If the provider is down longer, the email becomes a failed job. Keep trying longer with
`MAIL_TRIES` and `MAIL_BACKOFF` in `.env` — these cover all queued email, including password
reset and verification emails:

```ini
MAIL_TRIES=8
MAIL_BACKOFF=10,60,600
```

With those values the worker waits 10 seconds, then a minute, then 10 minutes before each remaining
try. For one email, call `tries` and `backoff` when queueing it:

```rust
mail::to(&order.user)
    .queue(OrderShipped::new(order)?)
    .tries(5)
    .backoff([30.seconds(), 5.minutes()])
    .await?;
```

Laravel renders the email when you queue it and encrypts it with the application key, so password
reset links are safe in the queue. Like every job it waits for the current database transaction to
commit, and a rollback discards it. Content is fixed at dispatch, so a delayed email shows the order
as it was then — when it must show data as of sending, dispatch a job that loads and `send`s:

```rust
#[job]
impl SendDeliveryUpdate {
    async fn handle(self) -> laravel::Result<()> {
        let order = Order::query().with(Order::user).find_or_fail(self.order_id).await?;

        mail::to(&order.user).send(OrderShipped::new(order)?).await?;

        Ok(())
    }
}
```

`send_background` inside a database transaction waits for the commit before delivering, and reports
delivery errors automatically.

**Recipient language (0.5.0).** Mail is translated into the language of the request that sends
it; chain `.locale("es")` before `queue`/`send` to switch into the recipient's language while the
mailable is evaluated (the locale is preserved when queued). Translate inside `Mailable::build`
or the template — not in the handler — and put `lang::get!`/`lang::choice!` there. Attach a stored
preference once with `Address::new(&user.email).with_locale(&user.locale)`; `#[mail(subject = "..")]`
subjects are translated automatically, and a subject method (`#[mail(subject = Self::subject)]`)
runs in the email's language. See `references/localization.md`.

### Attachments

```rust
#[derive(Mailable)]
#[mail(subject = "Invoice #{number}")]
pub struct InvoicePaid {
    pub number: i64,
    #[mail(attach)]
    pub invoice: Attachment,
}

Attachment::from_bytes(pdf, format!("Invoice-{number}.pdf"))
Attachment::from_path("resources/terms.pdf")                       // relative to the app base path
Attachment::from_url("https://acme.test/guides/onboarding.pdf")    // HTTPS, read at send time
Attachment::from_upload(&form.receipt).await?
Attachment::from_storage("invoices/42.pdf")                        // default disk
Attachment::from_storage_disk("s3", path)
```

Total attachments per email: 25 MiB. `.name(..)` and `.content_type(..)` override the filename and
MIME type (by default the name comes from the path or URL and the MIME type from the extension).

`from_bytes` and `from_upload` serialize the full bytes into a queued job's payload, while storage
attachments store only the path and read the file when the worker sends. For queued emails with
large files, store the upload on a shared disk first and attach it with `from_storage_disk` — chain
`.name(..)` because `store` generates a random filename, and keep the file on disk until the email
and any retries finish.

**Inline images.** `embed` attaches an image under a content ID; the HTML body or view shows it with a
`cid:` URL:

```rust
Message::new()
    .subject("Welcome to Acme")
    .embed("logo", Attachment::from_path("resources/images/logo.png"))
    .html(r#"<img src="cid:logo" alt="Acme"><p>Thanks for signing up.</p>"#)
```

### Configuration

| Variable | Sets | Default |
|---|---|---|
| `MAIL_MAILER` | Default mailer | `log` |
| `MAIL_FROM_ADDRESS`, `MAIL_FROM_NAME` | Default sender | `hello@example.com` / `APP_NAME` |
| `MAIL_QUEUE_CONNECTION`, `MAIL_QUEUE` | Where queued mail goes | Default queue |
| `MAIL_TRIES`, `MAIL_BACKOFF` | How many times a worker tries each queued email, and the seconds between tries (comma-separated) | `3` and `10,60` |
| `MAIL_LOGO_URL` | Header image | None (shows `APP_NAME`) |
| `RESEND_API_KEY` | Resend API key | — |
| `AWS_DEFAULT_REGION`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | SES credentials; unset, the AWS SDK defaults (IAM role) apply | — |
| `SES_CONFIGURATION_SET` | Sends every email with that configuration set | — |

| Transport | Description |
|---|---|
| `resend` | Resend's API. Needs only an API key, no Cargo feature |
| `ses` | Amazon SES. Requires the `ses` feature |
| `log` | Writes each email to the application log instead of sending |
| `failover` | Tries mailers in order until one succeeds |

The `log` mailer writes sender, recipients, subject, and plain-text body at `info`, HTML at
`debug`. It is the default, so a new application sends nothing until you choose a provider.

**Resend templates and topics.** `with` adds an option only the `resend` transport reads:

```rust
Message::new()
    .subject("Welcome to Acme")
    .with(resend::Template::new("welcome").variable("CTA_LINK", "https://acme.test/start"));

Message::new()
    .subject("What's new in October")
    .view(view("mail.changelog", data! { month => "October" }))
    .with(resend::Topic::new("product-updates"));
```

A Resend template supplies the body, so that message has no `view`, `html`, or `text` — and it fails
on SES, which has no body to send.

**Failing over.** `MAIL_MAILER=failover` tries `resend`, then `ses`, logging a warning when one fails
before moving on. To fail over in another order or between other mailers, define your own:

```rust
mail.add_mailer("failover", MailerConfig::failover(["ses", "resend"]));
```

**Defining your own mailers.** Create `src/config/mail.rs`, start from `Mail::from_env` (which
already includes the mailers above), and add yours:

```rust
// src/config/mail.rs
use laravel::config::mail::{Mail, Resend};
use laravel::config::{self, Env};

#[config::section]
fn mail(env: &Env) -> Mail {
    let mut mail = Mail::from_env(env);

    mail.add_mailer("marketing", Resend::new(env.require::<String>("RESEND_MARKETING_KEY")));

    mail
}
```

Declare `mod mail;` in `src/config/mod.rs`, then send with `mail::mailer("marketing")`.

`laravel::config::mail::Mail` gained `tries` and `backoff` fields (0.6.0) — an exhaustive struct
literal needs them or `..Mail::from_env(env)`.

### Tracing and logging

Each email is traced in a `mail.render` span and a `mail.send` span carrying the mailable's type, the
mailer, and IDs — but not addresses, subjects, or bodies. A queued email's job continues the trace of
the code that queued it. Each successful send writes a `debug` line under `laravel::mail`.

### Writing a transport

Implement `laravel::mail::Transport`. The transport receives an already-rendered, validated email;
return provider errors from `send` so workers retry. A `4xx` from `ensure_successful` other than
`408`, `409`, or `429` fails the email immediately without retrying.

Some providers accept the request with a `200`, then report in the body that they can't deliver the
email (a bounced address, say). Return a `laravel::queue::Refused` error to fail those without
retrying:

```rust
use laravel::queue::Refused;

if accepted.bounced {
    return Err(Refused::new("the recipient's address bounced").into());
}
```

```rust
impl Transport for PostmarkTransport {
    async fn send(&self, email: &Email) -> laravel::Result<SentMessage> {
        let accepted: Accepted = client::post("https://api.postmarkapp.com/email")
            .header("X-Postmark-Server-Token", &self.token)
            .json(json!({ "From": email.from().to_string(), "Subject": email.subject() }))
            .ensure_successful()
            .await?
            .json()?;

        Ok(SentMessage::new(accepted.id))
    }
}
```

Register the driver and add a mailer in `src/app.rs` (or inside a service provider when shipping the
transport as a crate). The driver factory runs lazily on the mailer's first send:

```rust
Application::configure()
    .with_config(|config, env| {
        config.set(PostmarkConfig { token: env.get::<String>("POSTMARK_TOKEN").unwrap_or_default() });

        config.mail.add_mailer("postmark", MailerConfig::custom("postmark"));
    })
    .with_services(|app| {
        app.mail().extend("postmark", async |app, _mailer| {
            let token = app.config().section::<PostmarkConfig>().token.clone();

            Ok(PostmarkTransport { token })
        });
    })
```

A custom transport may define provider-specific options by implementing `TransportOption`, attached
with `with` and read with `email.option::<T>()`:

```rust
impl TransportOption for MessageStream {
    const NAME: &'static str = "postmark.message_stream";
}

let stream = email.option::<MessageStream>()?.map(|option| option.0).unwrap_or_else(|| "outbound".into());
```

### Testing mail

`mail::fake()` records email instead of sending it. The fake keeps each mailable with the email it
rendered, so assertions can check the mailable's fields as well as the views, and it reads each file
attached with `from_path` or `from_storage` — so a template error or a missing attachment fails the
test even for a queued email.

```rust
let mail = mail::fake();

app.post(format!("/orders/{}/ship", order.id)).await.assert_redirect();

mail.assert_queued_to::<OrderShipped>(&user);
mail.assert_sent_to::<OrderShipped>("taylor@laravel.com");

mail.assert_queued_where::<OrderShipped>(|queued| {
    queued.has_to(&user.email) && queued.mailable().order.id == order.id
});
```

`assert_queued_to` / `assert_sent_to` (0.4.0) check the email's `To` recipients (pass a user that
converts to an `Address`, or an email address). Use `assert_queued_where` when you need to match
the recipient and the mailable's fields on the same email. `send` and `send_background` count as
sent; `queue` counts as queued.

| Method | Asserts or returns |
|---|---|
| `assert_sent::<T>()`, `assert_queued::<T>()` | A mailable of type `T` was sent, or queued, at least once |
| `assert_sent_to::<T>(r)`, `assert_queued_to::<T>(r)` | Recipient appears in `To` on a sent, or queued, email of type `T` |
| `assert_sent_where::<T>(p)`, `assert_queued_where::<T>(p)` | A sent, or queued, email of type `T` matches the predicate |
| `assert_sent_times::<T>(n)`, `assert_queued_times::<T>(n)` | Exactly `n` times |
| `assert_not_sent::<T>()` | No mailable of type `T` was sent or queued |
| `assert_nothing_sent()` | No email was sent or queued |
| `sent::<T>()`, `queued::<T>()` | Each email of type `T` with its mailable, in order |

The recorded email provides `subject()`, `html()`, `text()`, `has_to`, `has_cc`, `has_bcc`, and
`mailable()`. A queued email also exposes `connection()`, `queue()`, and `delay()`:

```rust
mail.assert_sent_where::<OrderShipped>(|sent| {
    sent.has_to("taylor@laravel.com")
        && sent.has_cc("sales@example.com")
        && sent.subject() == "Your order has shipped"
        && sent.html().is_some_and(|html| html.contains("Track your order"))
        && sent.mailable().order.id == order.id
});

mail.assert_queued_where::<OrderShipped>(|queued| {
    queued.connection() == "redis" && queued.queue() == "mail" && queued.delay() == 10.minutes()
});
```

To test a mailable on its own, render it with `mail::render` and inspect the `Email`:

```rust
let email = mail::render(OrderShipped::new(order)?)?;

assert_eq!(email.subject(), "Your order has shipped");
assert!(email.text().unwrap().contains("Order #42 is on its way."));
```

## Notifications

```rust
use laravel::mail::Mailable;
use laravel::notification;

pub struct InvoicePaid {
    pub invoice: Invoice,
}

#[notification]
impl InvoicePaid {
    fn mail(&self, user: &User) -> impl Mailable {
        InvoicePaidEmail { name: user.name.clone(), invoice_id: self.invoice.id }
    }

    fn sms(&self, _user: &User) -> String {
        format!("Invoice #{} is paid. Thanks!", self.invoice.id)
    }
}
```

A notification owns its data, so the fake can keep it for your tests; clone a value you still need
after sending (`InvoicePaid { invoice: invoice.clone() }`). Keep notifications short and
informational — for one email with its own layout and attachments (an order receipt), send a
mailable directly.

Channel methods are **synchronous** — load related data before sending, though route URLs,
configuration, and context values are available because Laravel calls them in the dispatching
handler or job. Every method in one `#[notification]` impl takes the same notifiable type; write a
second impl for `&Team`. A method that can fail returns `laravel::Result`, and any error aborts the
whole send before anything is delivered.

### Channel methods

`mail` returns anything implementing `Mailable`: a derived mailable, one that builds its message
itself, or a `Message`. Laravel attaches the notifiable's address as recipient, so the mailable
doesn't set `to`.

```rust
#[derive(Mailable)]
#[mail(subject = "Invoice #{invoice_id} is paid")]
pub struct InvoicePaidEmail {
    pub name: String,
    pub invoice_id: i64,
}
```

`sms` returns a `String` or `&str`, sent from `SMS_FROM`; return an `sms::Message` to use another
number:

```rust
fn sms(&self, _user: &User) -> sms::Message {
    sms::Message::new(format!("Invoice #{} is paid.", self.invoice.id)).from("+155****0199")
}
```

`slack` returns a `slack::Message` with blocks; it usually goes to a team's channel:

```rust
#[notification]
impl InvoicePaid {
    fn slack(&self, _team: &Team) -> laravel::Result<Message> {
        let url = route!(invoices::show, &self.invoice)?;
        let amount = format!("${:.2}", self.invoice.total as f64 / 100.0);

        Ok(Message::new(format!("Invoice #{} is paid", self.invoice.id))
            .section(Section::new("Invoice paid.").field("Amount", amount))
            .actions([Button::link("View invoice", url)]))
    }
}
```

### Sending

```rust
notification::to(&invoice.user).queue(InvoicePaid { invoice: invoice.clone() }).await?;
notification::to(&teams).send(WeeklySummary { report }).await?;

notification::to(&user)
    .queue(InvoicePaid { invoice })
    .delay(5.minutes())
    .on_queue("notifications")
    .await?;
```

`send` delivers immediately and waits for each provider. `to` accepts `&T`, a slice or `Vec` of
notifiables, a `Vec` of references, `&Authenticated<User>`, or a loaded relationship (`&invoice.user`,
`&team.members`). When one notification implements more than one notifiable type, Rust can't infer
the target from `&Vec<T>`, `&Authenticated<T>`, or a relationship wrapper — pass `teams.as_slice()`.

`queue` dispatches **one job per notifiable per channel**, so three users and two channels make six
jobs and a failed text message retries only that text message. Without `on_connection`/`on_queue`,
email jobs use `MAIL_QUEUE_CONNECTION`/`MAIL_QUEUE`, SMS jobs use `SMS_QUEUE_CONNECTION`/`SMS_QUEUE`,
and Slack and package-channel jobs use the default connection and queue. Email jobs also follow
`MAIL_TRIES` and `MAIL_BACKOFF`. Queueing inside a database
transaction defers dispatch until commit, and a rollback discards the notifications.

Since 0.5.0 `notification::to(&user).locale("es").queue(..)` sends in the recipient's language
(preserved when queued), and each recipient of a multi-recipient send gets their own preferred
language — from the `Address` returned by `mail_address` for email, or a `preferred_locale()`
method on the channel's recipient trait (e.g. `ReceivesSms`) for other channels. Translate inside
`to_mail`/`to_sms`, not the handler. See `references/localization.md`.

### Notifiables

Notifiables implement `ReceivesMail` (`mail_address`), `ReceivesSms` (`sms_number`), and
`ReceivesSlack` (`slack_route`):

```rust
use laravel::mail::Address;
use laravel::notification::{ReceivesMail, ReceivesSlack, ReceivesSms};
use laravel::slack::Route;
use laravel::sms::PhoneNumber;

impl ReceivesMail for User {
    fn mail_address(&self) -> Option<Address> {
        Some(Address::new(&self.email).with_name(&self.name))
    }
}

impl ReceivesSms for User {
    fn sms_number(&self) -> Option<PhoneNumber> {
        self.phone.as_deref().map(PhoneNumber::new)
    }
}

impl ReceivesSlack for Team {
    fn slack_route(&self) -> Option<Route> {
        self.slack_channel_id.as_deref().map(Route::channel)
    }
}
```

**A notifiable must implement every channel its notifications build** — sending a notification
with an `sms` method to a type without `ReceivesSms` is a compile error, not a runtime skip.
Returning `None` from one of these methods is the runtime way to skip a channel for one
notifiable: a user who signed up without a phone number still gets the email.

### Choosing channels per notifiable

By default every channel in the `#[notification]` block is used. To let recipients opt in or out, add
a `channels` method, which runs once per notifiable **before** any message is built:

```rust
use laravel::notification::{Mail, Selected, Sms};

#[notification]
impl InvoicePaid {
    fn channels(&self, user: &User, channels: &mut Selected<Self, User>) {
        channels.add(Mail);

        if user.sms_alerts && self.invoice.total >= 10_000 {
            channels.add(Sms);
        }
    }
}
```

`channels` can't wait or fail, so it can't query the database — load what it needs onto the
notifiable or notification beforehand.

### Package channels

To send through a package channel, annotate a method with `#[via(..)]` and the channel type, and
implement `Receives<C>` on the notifiable:

```rust
use discord_notifications::{Discord, DiscordMessage};
use laravel::notification::Receives;

#[notification]
impl InvoicePaid {
    #[via(Discord)]
    fn discord(&self, _user: &User) -> DiscordMessage {
        DiscordMessage::new(format!("Invoice #{} is paid.", self.invoice.id))
    }
}

impl Receives<Discord> for User {
    fn route(&self) -> Option<String> {
        self.discord_webhook_url.clone()
    }
}
```

As with built-in channels, the channel is included by default whenever `route` returns `Some`. With a
`channels` method, include it with `channels.add(Discord)` — type-checked, so it only compiles if the
notification defines a `#[via(Discord)]` method and the notifiable implements `Receives<Discord>`.

**Writing a channel.** A channel is a unit struct with `#[notification::channel]` on its `impl`,
holding an async `send` that takes a route and a message, plus an optional `check`:

```rust
#[notification::channel(name = "discord")]
impl Discord {
    async fn send(webhook_url: String, message: DiscordMessage) -> laravel::Result<()> {
        client::post(webhook_url)
            .redact_url()
            .json(&message)
            .ensure_successful()
            .await?;

        Ok(())
    }

    fn check(message: &DiscordMessage) -> laravel::Result<()> {
        if message.content.chars().count() > 2000 {
            return Err(laravel::abort_with(500, "a Discord message holds at most 2,000 characters"));
        }

        Ok(())
    }
}
```

`send`'s argument types become the channel's route and message types; both must implement
`Serialize` and `Deserialize` because a queued job stores them. `send` runs in the application's
context, so it may read configuration and resolve services. `check` runs on each message as the
notification builds it, so a message the provider would refuse fails at the call site and in your
tests rather than on a worker — use it for documented provider limits.

When `send` returns an error, a queued notification retries unless the error came from a `4xx`
other than `408`, `409`, or `429` (`ensure_successful` already stops retries on a deleted webhook's
`404`). If your channel uses a provider's own client crate or the provider reports failures another
way, return `laravel::queue::Refused` for a message that can never be delivered:

```rust
use laravel::queue::Refused;

if reply.error.as_deref() == Some("bot_blocked") {
    return Err(Refused::new("the user blocked the bot").into());
}
```

The reason passed to `Refused::new` appears in logs and with the failed job, so leave out secrets
such as a webhook URL.

`redact_url()` keeps secrets (like a webhook URL) out of traces. When queued, Laravel records the
channel's `name` in the job payload; without `name` it defaults to the struct's full module path
(`discord_notifications::channels::Discord`). An explicit `name` decouples queued jobs from your
module layout, so moving or renaming the struct doesn't break in-flight jobs.

### Testing notifications

`notification::fake()` records notifications instead of sending them, but still builds and renders
each message as a real send would — so a template error or an invalid phone number fails the test.

```rust
let notifications = notification::fake();

app.post(format!("/invoices/{}/pay", invoice.id)).await.assert_redirect();

notifications.assert_sent_to_where::<InvoicePaid>(&user, |sent| {
    sent.notification().invoice.id == invoice.id && sent.sms().is_none()
});
```

| Method | Asserts or returns |
|---|---|
| `assert_sent::<T>()` | A notification of type `T` was sent or queued at least once |
| `assert_sent_to::<T>(&notifiable)` | One was sent or queued to this notifiable |
| `assert_sent_to_where::<T>(&notifiable, p)` | One to this notifiable matches the predicate |
| `assert_not_sent_to::<T>(&notifiable)` | None went to this notifiable |
| `assert_sent_where::<T>(p)` | One notification of type `T`, for one notifiable, matches |
| `assert_sent_times::<T>(n)` | Notifications of type `T` reached exactly `n` notifiables |
| `assert_not_sent::<T>()` | No notification of type `T` was sent or queued |
| `assert_nothing_sent()` | Nothing was sent or queued |
| `sent::<T>()` | Each `SentNotification` of type `T` with its notification, in order |

A `SentNotification` exposes `notification()` (the original), `queued()` (queued rather than sent
synchronously), `mail()` (the rendered email), `mailable::<M>()` (the mailable struct that built it),
`sms()`, and `message::<C>()` for Slack and package channels. Each accessor returns `None` when that
channel was skipped for the notifiable:

```rust
notifications.assert_sent_to_where::<InvoicePaid>(&user, |sent| {
    sent.queued()
        && sent.mail().is_some_and(|email| email.subject() == format!("Invoice #{} is paid", invoice.id))
        && sent.mailable::<InvoicePaidEmail>().is_some_and(|mail| mail.name == user.name)
});

notifications.assert_sent_to_where::<InvoicePaid>(&team, |sent| {
    sent.message::<Slack>().is_some_and(|message| message.text().contains("Invoice #"))
});
```

The fake records both sent and queued notifications; use `queued()` to tell them apart.

## SMS

```rust
sms::to("+155****0123").send("Your sign-in code is 913642").await?;
sms::to(phone).send(Message::new("Your order shipped.").from("+155****0199")).await?;
sms::to(phone).queue("Your order shipped.").delay(5.minutes()).on_queue("sms").await?;
sms::to(phone).sender("alerts").send("The deploy finished.").await?;
```

Numbers must be E.164 (`+` and country code); `sms::to` accepts `&str`, `String`, or `PhoneNumber`
and strips spaces, dashes, dots, and parentheses, but a number without a country code fails. Laravel
validates recipient and body before calling Telnyx, so an invalid number or empty message fails at
`send`.

Messages are **not** truncated: Telnyx splits them into segments and bills per segment (160
characters for GSM text, 70 with emoji or non-GSM characters), so keep alerts and codes concise.
Queued messages are encrypted with the app key, so sign-in codes are safe to queue; a retry doesn't
text twice, because every attempt sends Telnyx the same idempotency key.

| Variable | Sets | Default |
|---|---|---|
| `SMS_SENDER` | Default sender | `log` |
| `SMS_FROM` | Originating number / short code / sender ID | None |
| `SMS_QUEUE_CONNECTION`, `SMS_QUEUE` | Where queued SMS goes | Default queue |
| `TELNYX_KEY`, `TELNYX_MESSAGING_PROFILE_ID` | Telnyx credentials | — |

The `log` sender writes each recipient at `info` and the body at `debug`; raise the level to read
codes locally:

```ini
LOG_LEVEL=info,laravel::sms=debug
```

Telnyx needs to know which number a message comes from, so set `SMS_FROM`,
`TELNYX_MESSAGING_PROFILE_ID`, or both. With only a messaging profile, Telnyx picks a number from the
profile's pool. `send` returns once Telnyx accepts the message — carrier rejections (e.g.
unregistered 10DLC) appear in the message's status in the Telnyx portal, not as an error.

Extra senders:

```rust
config.sms.add_sender(
    "alerts",
    Telnyx::new(key)
        .messaging_profile_id("40017f8e-49bd-4f6a-a7a2-9c1b5d7a2f61")
        .from("+155****0150"),
);
```

A sender's `from` replaces `SMS_FROM` for its messages, falling back to `SMS_FROM` when unset; a
number set on the message overrides both. `sender` works with `send` and `queue`.

### Testing SMS

`sms::fake()` records messages instead of sending them and checks each as a real send would, so an
invalid number still fails the test.

```rust
let sms = sms::fake();

app.post(format!("/orders/{}/ship", order.id)).await.assert_redirect();

sms.assert_sent_where(|message| {
    message.to() == "+155****0123" && message.text().contains("has shipped")
});
```

| Method | Asserts or returns |
|---|---|
| `assert_sent_where(p)`, `assert_queued_where(p)` | A sent, or queued, message matches the predicate |
| `assert_sent_times(n)`, `assert_queued_times(n)` | Exactly `n` messages were sent, or queued |
| `assert_nothing_sent()` | No message was sent or queued |
| `sent()`, `queued()` | Each sent, or queued, message, in order |

The predicate receives the message with `to()`, `from()`, and `text()`. A queued message also has
`connection()`, `queue()`, and `delay()`:

```rust
sms.assert_queued_where(|message| message.queue() == "sms" && message.delay() == 5.minutes());
```

## Slack

```rust
use laravel::slack::{Button, Message, Section};

let message = Message::new("Invoice #42 was paid")
    .header("Invoice paid")
    .section(Section::new("Invoice paid.").field("Amount", "$1,200"))
    .divider()
    .image("https://example.com/charts/revenue.png", "Revenue this month")
    .actions([Button::link("View invoice", url).primary()])
    .context(["Sent by Example"]);
```

`Message::new(fallback_text)` takes the text Slack shows in desktop and mobile notifications and
exposes to screen readers instead of the blocks, so keep it aligned with the block content.

### Setup

The Slack app is the bot that posts your messages; its token goes in `SLACK_BOT_TOKEN`. Create the
app at api.slack.com/apps, add the `chat:write` bot scope, install it to the workspace, and copy the
`xoxb-` bot token. Invite the app to each channel with `/invite @YourApp`; add `chat:write.public` to
post to any public channel without an invitation (private channels always need one). Configure
`SLACK_SIGNING_SECRET` when messages include buttons or menus.

| Variable | Sets |
|---|---|
| `SLACK_BOT_TOKEN` | The bot's token for your own workspace |
| `SLACK_SIGNING_SECRET` | Verifies incoming interaction requests |
| `SLACK_CLIENT_ID`, `SLACK_CLIENT_SECRET` | OAuth credentials for distributing the app |

### Routing notifications

`Route::channel` takes a channel ID (`C0123ABCDEF`) or a name (`#ops`); prefer IDs, which survive
renames. Passing a user ID (`U0123ABCDEF`) posts to that user's DMs once the app's **Messages Tab**
is enabled under **App Home**. `Route::webhook` routes through an incoming webhook instead, which
needs no bot token but is bound to one channel and can't customize the sender's username or icon.

```rust
impl ReceivesSlack for Team {
    fn slack_route(&self) -> Option<Route> {
        self.slack_channel_id.as_deref().map(Route::channel)
    }
}
```

`None` means the notifiable receives no Slack messages.

**Posting to your users' workspaces.** Each customer adds your app through Slack's OAuth flow, which
gives you a bot token for their workspace. Add your HTTPS callback URL under **Redirect URLs**, add
the scopes you need (`chat:write`, `incoming-webhook`), and activate public distribution under
**Manage Distribution**. Laravel reads `SLACK_CLIENT_ID`/`SLACK_CLIENT_SECRET` into the `slack`
configuration, so `slack::authorize_url` and `slack::install` use them automatically.

```rust
pub async fn connect(session: Session) -> laravel::Result<Redirect> {
    let state = laravel::str::random(40);

    session.put("slack_state", &state);

    Ok(Redirect::to(slack::authorize_url(&state, ["chat:write", "incoming-webhook"])?))
}

pub async fn callback(
    user: Authenticated<User>,
    session: Session,
    Query(Callback { code, state: sent }): Query<Callback>,
) -> laravel::Result<Redirect> {
    let state = session.pull::<String>("slack_state");
    laravel::abort_unless(state.as_deref() == Some(sent.as_str()), 403)?;

    let installation = slack::install(&code).await?;

    let mut team = Team::find_or_fail(user.team_id).await?;

    update!(team {
        slack_channel_id: installation.webhook.map(|webhook| webhook.channel_id),
        slack_bot_token: installation.bot_token,
    })
    .await?;

    Ok(Redirect::to("/settings/notifications"))
}
```

The random `state` stored in the session and checked on the callback stops another site connecting
its own workspace to a customer's team. When the customer cancels, Slack returns an `error` query
parameter instead of a `code`, so the callback responds with a `400`. Register both handlers in
`routes::web` behind `Authenticate` so the session middleware is active.

To route through the customer's own token, read the `Encrypted<String>` column and pass it to
`.token(..)` — Laravel decrypts it automatically when the model loads:

```rust
impl ReceivesSlack for Team {
    fn slack_route(&self) -> Option<Route> {
        Some(
            Route::channel(self.slack_channel_id.as_deref()?)
                .token(self.slack_bot_token.as_ref()?.as_str()),
        )
    }
}
```

### Text and escaping

Slack reads `&`, `<`, `>` as markup — `<!channel>` notifies a whole channel and `<url|label>` is a
link — and Laravel escapes them in every string you supply, so user text can't notify the channel.
Formatting (`*bold*`, `_italic_`, `` `code` ``) still works.

| Function | Returns |
|---|---|
| `slack::markdown!("*{}* paid", name)` | `format!`-style markdown, escaping interpolated args unless they are `Markdown` |
| `slack::mention(user_id)` | `<@U0123ABCDEF>` mention that notifies the user |
| `slack::link(url, label)` | Link with an escaped label |
| `slack::date(timestamp)` | Time rendered in each reader's time zone |
| `Markdown::raw(markup)` | Your own markup (e.g. `<!here>`) — never user text |

```rust
let text = slack::markdown!(
    "{} deployed {} at {}",
    slack::mention("U0123ABCDEF"),
    slack::link("https://forge.test", "forge.test"),
    slack::date(laravel::now()),
);
```

### Blocks

Chain block methods on `Message` to stack Block Kit elements top to bottom:

| Method | Adds |
|---|---|
| `header(text)` | Large, bold, plain text |
| `section(section)` | A `Section`, or text for one |
| `divider()` | A line between blocks |
| `image(url, alt_text)` | An image |
| `actions(elements)` | Buttons and menus side by side |
| `context(elements)` | Small text and images |
| `block(block)` | Any block, including a `serde_json::Value` for blocks without a builder (like `rich_text`) |

A `Section` holds markdown text, up to ten two-column fields, and a single `accessory` element (a
button, menu, or `Image::new(url, alt)`). `actions` and `context` accept an array of homogeneous
elements, or a tuple when mixing types:
`.context((Image::new(avatar_url, "Taylor"), "Deployed by Taylor"))`.

`Button::link(label, url)` opens a URL; `Button::action(label, action)` triggers an interactive
action. Chain `.primary()` for green, `.danger()` for red, and `.confirm("Refund $1,200?")` to require
confirmation. While designing, print `message.builder_url()` for Slack's Block Kit Builder preloaded
with your blocks.

### Message options

`thread(ts)` replies inside an existing thread, `reply_broadcast()` also echoes the reply to the
channel, and `unfurl_links(false)` / `unfurl_media(false)` disable automatic previews. To post under
another name or icon, call `username(name)`, `icon_emoji(":rocket:")`, or `icon_url(url)` — these need
the `chat:write.customize` scope, and webhooks ignore them.

```rust
Message::new("Deploy finished.")
    .thread(&self.thread_ts)
    .unfurl_links(false)
    .username("Deploy bot")
    .icon_emoji(":rocket:")
```

### Slack's limits

Slack refuses messages over its Block Kit limits — 50 blocks a message, 3,000 characters of section
text, 75 characters in a button label. Laravel checks each message before sending, so an over-limit
message fails in your tests rather than only in production. When Slack refuses for another reason the
send fails with Slack's error, like `channel_not_found` or `not_in_channel`.

### Buttons, menus, and actions

An interaction endpoint is only needed for `Button::action` and menus; link buttons and one-way
notifications need none. Add `route.post("/slack/interactions", slack::interactions)` to `routes::api`
(which skips CSRF), enable **Interactivity** with that Request URL, turn off **Socket Mode**, and put
the **Signing Secret** in `SLACK_SIGNING_SECRET`. Slack expects a response within three seconds, so
`slack::interactions` queues each action and responds immediately — run a queue worker, or set
`QUEUE_CONNECTION=sync` in development.

An action is a serializable struct with `#[slack::action]` on the `impl` defining an async `handle`:

```rust
#[derive(Serialize, Deserialize)]
pub struct Refund {
    pub invoice_id: i64,
}

#[slack::action]
impl Refund {
    async fn handle(self, interaction: &Interaction) -> laravel::Result<()> {
        let user = User::first_where(User::slack_id.eq(interaction.user_id())).await?;

        let Some(user) = user else {
            return interaction.reply("Connect your Slack account to refund invoices.").await;
        };

        if !user.is_admin {
            return interaction.reply("Only admins can refund invoices.").await;
        }

        let mut invoice = Invoice::find_or_fail(self.invoice_id).await?;

        update!(invoice { refunded_at: laravel::now() }).await?;

        let message = slack::markdown!(
            "Invoice #{} refunded by {}",
            self.invoice_id,
            slack::mention(interaction.user_id()),
        );

        interaction.update(message).await
    }
}
```

Actions are discovered automatically as long as their module is declared in `src/lib.rs`. `handle`
takes `self`, and optionally `&Interaction`, `Inject<T>` services, and `Section<T>` config sections;
it returns `()` or `laravel::Result<()>`. The message stores the action's fields, so keep them to IDs
and load the rest in `handle`. Nobody can tamper with the fields (Slack signs each request), but
anyone who can see the message can click — always check permissions in `handle`. Because actions run
as queued jobs, `#[slack::action]` accepts `#[job]` options such as `queue`, `tries`, and a stable
`name`.

To populate `slack_id`, look it up by email with Slack's `users.lookupByEmail` (requires the
`users:read.email` scope) and cache it, or store it when a user connects via OAuth.

**Menus.** `Select` shows a dropdown of up to 100 custom options bound to actions of the same type:

```rust
let priority = Select::new("Set priority")
    .option("Low", SetPriority { incident_id: 7, level: Level::Low })
    .option("High", SetPriority { incident_id: 7, level: Level::High });

Message::new("Incident #7 opened").actions([priority])
```

`Overflow` is a compact "⋯" button with up to five options, pairing well with `Section::accessory`.
`UsersSelect::new(label, action)` picks a workspace user (`interaction.selected_user()`), and
`ConversationsSelect::new(label, action)` picks a channel
(`interaction.selected_conversation()`).

**Replying.** `Interaction` responds through the response URL Slack includes with each payload, so it
needs no bot token. `reply` sends an ephemeral message only the clicker sees; `update` replaces the
original message; `delete` removes it. All accept plain text, `slack::Markdown`, or a full
`slack::Message`. Slack permits up to five replies per interaction within 30 minutes.

```rust
interaction.update(Message::new("Invoice #42 refunded").section(Section::new("Invoice *#42* has been refunded."))).await?;
interaction.delete().await?;
```

### Testing Slack

The notification fake records Slack messages alongside other channels, and `message::<Slack>()`
returns the built message:

```rust
use laravel::notification::{self, Slack};

let notifications = notification::fake();

app.post(format!("/teams/{}/deployments", team.id)).await.assert_ok();

notifications.assert_sent_to_where::<Deployed>(&team, |sent| {
    sent.message::<Slack>().is_some_and(|message| message.text().contains("was deployed"))
});
```

A message over Slack's limits fails the test as it would fail a real send. To check the JSON Slack
receives, fake the HTTP client instead and read the body of the request to
`slack.com/api/chat.postMessage`.

Guides: <https://laravel.com/rust/docs/mail> ·
<https://laravel.com/rust/docs/notifications> ·
<https://laravel.com/rust/docs/sms> ·
<https://laravel.com/rust/docs/slack>
