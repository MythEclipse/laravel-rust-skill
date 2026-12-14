> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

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
`Serialize`. Options: `subject` (with `{field}` interpolation), `view`, `text`, `to`, `attach`.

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
| `send_background` | In-process task; no retry, doesn't survive a restart |

With `#[mail(to)]` on the mailable, skip `mail::to` and call `mail::queue(mailable)` directly.
`to`/`cc`/`bcc` accept `&str`, `String`, `(email, name)`, `Address`, or a slice/`Vec` of them.
Implement `From<&User> for Address` once to pass users directly.

Building the message by hand is still supported when you need full control:

```rust
use laravel::mail::{self, Mailable, Message};
use laravel::view::{data, view};

impl Mailable for OrderShipped {
    fn build(&self) -> laravel::Result<Message> {
        Ok(Message::new()
            .subject(format!("Order #{} has shipped", self.order_id))
            .view(view("mail.order-shipped", data! { order_id => self.order_id })))
    }
}
```

Attachments:

```rust
#[derive(Mailable)]
#[mail(subject = "Invoice #{number}")]
pub struct InvoicePaid {
    pub number: i64,
    #[mail(attach)]
    pub invoice: Attachment,
}

Attachment::from_bytes(pdf, "Invoice-42.pdf")
Attachment::from_path("resources/terms.pdf")
Attachment::from_url("https://acme.test/guides/onboarding.pdf")
Attachment::from_upload(&form.receipt).await?
Attachment::from_storage("invoices/42.pdf")
```

Total attachments per email: 25 MiB. `.name(..)` and `.content_type(..)` override the filename
and MIME type.

Configuration:

| Variable | Sets | Default |
|---|---|---|
| `MAIL_MAILER` | Default mailer | `log` |
| `MAIL_FROM_ADDRESS`, `MAIL_FROM_NAME` | Default sender | `hello@example.com` / `APP_NAME` |
| `MAIL_QUEUE_CONNECTION`, `MAIL_QUEUE` | Where queued mail goes | Default queue |
| `MAIL_LOGO_URL` | Header image | None (shows `APP_NAME`) |
| `RESEND_API_KEY` | Resend API key | — |

The `log` mailer writes sender, recipients, subject, and plain-text body at `info`, HTML at
`debug`. `failover` tries mailers in order until one succeeds. `ses` needs the `ses` feature.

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

Channel methods are **synchronous** — load related data before sending. Every method in one
`#[notification]` impl takes the same notifiable type; write a second impl for `&Team`. A method
that can fail returns `laravel::Result`, and any error aborts the whole send before anything is
delivered.

```rust
notification::to(&invoice.user).queue(InvoicePaid { invoice: invoice.clone() }).await?;
notification::to(&teams).send(WeeklySummary { report }).await?;

notification::to(&user)
    .queue(InvoicePaid { invoice })
    .delay(5.minutes())
    .on_queue("notifications")
    .await?;
```

`to` accepts `&T`, a slice or `Vec` of notifiables, `&Authenticated<User>`, or a loaded
relationship (`&invoice.user`, `&team.members`). When one notification implements more than one
notifiable type, pass `teams.as_slice()` so Rust can infer the target.

Notifiables implement `ReceivesMail` (`mail_address`), `ReceivesSms` (`sms_number`), and
`ReceivesSlack` (`slack_route`). Laravel attaches the notifiable's address automatically, so the
mailable doesn't set `to`.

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

`#[via(Channel)]` and package channels extend the set; `notification::fake()` records sends in
tests.

## SMS

```rust
sms::to("+15555550123").send("Your sign-in code is 913642").await?;
sms::to(phone).send(Message::new("Your order shipped.").from("+15555550199")).await?;
sms::to(phone).queue("Your order shipped.").delay(5.minutes()).on_queue("sms").await?;
sms::to(phone).sender("alerts").send("The deploy finished.").await?;
```

Numbers must be E.164 (`+` and country code); spaces, dashes, dots, and parentheses are stripped,
but a number without a country code fails. Laravel validates recipient and body before calling
Telnyx, so an invalid number or empty message fails at `send`. Queued messages are encrypted with
the app key, so sign-in codes are safe to queue.

| Variable | Sets | Default |
|---|---|---|
| `SMS_SENDER` | Default sender | `log` |
| `SMS_FROM` | Originating number / short code / sender ID | None |
| `SMS_QUEUE_CONNECTION`, `SMS_QUEUE` | Where queued SMS goes | Default queue |
| `TELNYX_KEY`, `TELNYX_MESSAGING_PROFILE_ID` | Telnyx credentials | — |

Extra senders:

```rust
config.sms.add_sender("alerts", Telnyx::new(key).messaging_profile_id("..").from("+15555550150"));
```

`send` returns once Telnyx accepts the message — carrier rejections (e.g. unregistered 10DLC)
appear in the Telnyx portal, not as an error. `sms::fake()` stubs sends in tests.

## Slack

```rust
use laravel::slack::{Button, Message, Section};

let message = Message::new("Invoice #42 was paid")
    .section(Section::new("Invoice paid.").field("Amount", "$1,200"))
    .actions([Button::link("View invoice", url).primary()]);
```

Slack reads `&`, `<`, `>` as markup, and Laravel escapes them in every string you supply, so user
text can't `<!channel>`. Formatting (`*bold*`, `_italic_`, `` `code` ``) still works.

| Function | Returns |
|---|---|
| `slack::markdown!("*{}* paid", name)` | `format!`-style markdown, escaping interpolated args |
| `slack::mention(user_id)` | `<@U0123>` mention |
| `slack::link(url, label)` | Link with an escaped label |
| `slack::date(timestamp)` | Time rendered in each reader's time zone |
| `Markdown::raw(markup)` | Your own markup — never user text |

Buttons: `Button::link(label, url).primary()`, `Button::action(label, payload).danger().confirm("..")`.
Handle clicks with `#[laravel::slack::action]` on a payload impl, and `interactions` for the
incoming request. Notifications post to Slack through the notification's `slack` method;
`slack::fake()` records messages in tests.

Guides: <https://laravel.com/rust/docs/mail> ·
<https://laravel.com/rust/docs/notifications> ·
<https://laravel.com/rust/docs/sms> ·
<https://laravel.com/rust/docs/slack>
