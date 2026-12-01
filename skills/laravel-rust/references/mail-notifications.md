> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Mail, Notifications, SMS, Slack

Modules: `laravel::mail`, `laravel::notification`, `laravel::sms`, `laravel::slack`.
`#[notification]` is documented on the module page itself; there is no separate
`laravel/attr.notification` page (HTTP 404) — the crate-root `attr.notification`
URL renders the same module docs.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Pre-validating recipients before `send`: each send renders into an `Email` before returning, so a failing view or invalid address already fails the send. ✅ Handle the `laravel::Result`.
- ❌ Hand-rolled channel fan-out per user. ✅ `#[notification]` impl with `mail`/`sms`/`slack`/`#[via(Channel)]` methods; `notification::to(&n).send(..)`.
- ❌ Building user text as Slack markdown directly: every string sent as markdown is escaped, so user text can't mention a channel or add links. ✅ `markdown!`, `mention`, `link`, `date` for markdown that passes through as-is.
- ❌ Counting or splitting SMS text yourself. ✅ Laravel doesn't; it validates number, non-empty text, and `from` control characters before returning.
- ❌ A fallible message builder returning a bare message. ✅ Return `laravel::Result` of it; the attribute wraps non-`Result` methods, the traits always return `Result`.
- ❌ Expecting a missing Telnyx key to fail at boot. ✅ It fails on send; only the `SMS_SENDER` default must exist at boot.
- ❌ Expecting addresses/subjects in tracing spans. ✅ Mail/SMS spans carry IDs and counts, not addresses, subjects, or bodies.

## API surface

### mail
- `Mailable::build(&self) -> laravel::Result<Message>`; `Message::new().subject(..).view(view("mail.order-shipped", data! { .. }))`.
- `mail::to("addr").send(m)` / `.queue(m)` / `.send_background(m)`; named mailers choose the transport.
- Tracing: `mail.render` per send/queue/render (`mail.mailable`, `mail.message.id`); `mail.send` per transport call (`mail.mailer`, `mail.transport`, `mail.message.id`, `mail.recipients` count, `mail.provider.message_id`); failover mailer adds one `mail.send` per mailer tried; success logs `debug` under target `laravel::mail`.

### notification
- `#[notification]` on the impl implements `Notification`, `ToMail`, `ToSms`, `ToChannel` from its `mail`, `sms`, `slack`, `#[via(Channel)]` methods.
- `notification::to(&user).send(n)` / `notification::to(&team).queue(n)`; `notification::fake()` for tests.
- Notifiable traits: `ReceivesMail::mail_address(&self) -> Option<Address>`, `ReceivesSms::sms_number(&self) -> Option<PhoneNumber>`; `#[derive(Mailable)]` with `#[mail(subject = "..")]`.

### sms
- `sms::to("+15555550123").send(text)` / `.queue(text).delay(5.minutes())` / `.sender("alerts").send(text)`; `PhoneNumber::new(..)`; named senders choose the provider.
- Tracing: `sms.send` span (sender name, driver, message ID, provider message ID); `SMS sent` at `debug`, target `laravel::sms`; `sms::fake()` for tests.

### slack
- `Message::new(text).section(Section::new(..).field(k, v)).actions([..])`; `Button::link(label, url).primary()`, `Button::action(label, payload).danger().confirm(..)`.
- `#[laravel::slack::action]` on a payload impl runs an `Action` when a button/menu is used; `interactions` handles incoming interactions.
- `markdown!`, `mention`, `link`, `date` build `Markdown` sent as-is. Notifications post to Slack through the `notification::Slack` channel; `slack::fake()` for tests.

## Worked example

```no_run
use laravel::mail::{self, Mailable, Message};
use laravel::view::{data, view};

struct OrderShipped { order_id: u64 }

impl Mailable for OrderShipped {
    fn build(&self) -> laravel::Result<Message> {
        Ok(Message::new()
            .subject(format!("Order #{} has shipped", self.order_id))
            .view(view("mail.order-shipped", data! { order_id => self.order_id })))
    }
}

# async fn example() -> laravel::Result<()> {
mail::to("taylor@laravel.com").send(OrderShipped { order_id: 42 }).await?;
mail::to("taylor@laravel.com").queue(OrderShipped { order_id: 42 }).await?;
mail::to("taylor@laravel.com").send_background(OrderShipped { order_id: 42 })?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/mail/index.html

```no_run
use laravel::mail::{Address, Mailable};
use laravel::notification;
use laravel::notification::{ReceivesMail, ReceivesSms};
use laravel::sms::PhoneNumber;

pub struct User { pub name: String, pub email: String, pub phone: Option<String> }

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

#[derive(Mailable)]
#[mail(subject = "Invoice #{invoice_id} is paid")]
pub struct InvoicePaidEmail { pub name: String, pub invoice_id: u64 }

pub struct InvoicePaid { pub invoice_id: u64 }

#[notification]
impl InvoicePaid {
    fn mail(&self, user: &User) -> impl Mailable {
        InvoicePaidEmail { name: user.name.clone(), invoice_id: self.invoice_id }
    }

    fn sms(&self, _user: &User) -> String {
        format!("Invoice #{} is paid.", self.invoice_id)
    }
}

# async fn example(user: User, team: Vec<User>) -> laravel::Result<()> {
notification::to(&user).send(InvoicePaid { invoice_id: 42 }).await?;
notification::to(&team).queue(InvoicePaid { invoice_id: 42 }).await?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/notification/index.html

```no_run
use laravel::sms;
use laravel::time::ToSpan;

# async fn example() -> laravel::Result<()> {
sms::to("+15555550123").send("Your sign-in code is 913642").await?;
sms::to("+15555550123").queue("Your order shipped.").delay(5.minutes()).await?;
sms::to("+15555550123").sender("alerts").send("The deploy finished.").await?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/sms/index.html

```rust
let message = Message::new("Invoice #42 was paid")
    .section(Section::new(slack::markdown!("{} paid *#42*.", slack::mention("U0123ABC"))).field("Amount", "$1,200"))
    .actions([
        Button::link("View invoice", "https://forge.test/invoices/42").primary(),
        Button::action("Refund", Refund { invoice: 42 }).danger().confirm("Refund $1,200?"),
    ]);
```
https://docs.rs/laravel-rust/0.1.1/laravel/slack/index.html

## Configuration

- Feature `ses` enables the `ses` mail transport; transports: Resend, Amazon SES, or your own.
- `MAIL_MAILER` selects the default mailer. `SMS_SENDER` selects the default SMS sender; it must exist when the application boots.
- SMS drivers: Telnyx, or into the log. No other env vars or feature flags documented on these module pages.
