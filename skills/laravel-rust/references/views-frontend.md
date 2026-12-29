> Verified against the laravel-rust 0.7.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-29 — re-verify before relying on signatures if the project pins a different 0.7.x.

# Views, Inertia, templates, and head metadata

Official guides: `inertia`, `views`, `templates`, `head`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Building HTML strings in a handler. ✅ Templates in `resources/views`; the handler gathers data.
- ❌ Passing a file path or extension to `view(..)`. ✅ Dotted name: `admin.profile` is `resources/views/admin/profile.html`.
- ❌ Calling `inertia::render` on a route outside `web`. ✅ It needs `HandleInertiaRequests`; elsewhere it's a server error.
- ❌ Sending a model straight into props without checking fields. ✅ Every prop is visible in the browser — `#[serde(skip)]` private fields (`PasswordHash`/`RememberToken` can't serialize at all).
- ❌ Prop keys in the wrong case. ✅ Keys keep exactly the casing you write; write `canEdit => can_edit` when the frontend wants camelCase.
- ❌ A `null` branch beside a prop helper. ✅ Use `inertia::null()` so both branches share one `Prop` type.
- ❌ A missing view or variable at runtime. ✅ It is a `500`; in debug mode the error points at the template file and line.
- ❌ Expecting SSR to be on. ✅ `INERTIA_SSR=true`, `npm run build:ssr`, then `node bootstrap/ssr/app.js` — the bundle must exist before startup outside debug.
- ❌ Borrowing a handler local inside `inertia::defer`/`optional`/`lazy`. ✅ `async move` and capture owned copies — callbacks run after the handler returns.
- ❌ A `merge` prop that is also `.live(..)`. ✅ Merge props can't be live; refresh them with a partial reload.
- ❌ Assuming an Inertia XHR can follow a cross-domain redirect. ✅ `inertia::location(..)` for external URLs and forced full reloads.
- ❌ Relying on the back button to hide a logged-out session's pages. ✅ `configure` → `encrypt_history(true)`, then `inertia::clear_history()?` on logout.
- ❌ Marking handler-built HTML `|safe`. ✅ `with_html` with `Html::raw` — and never pass untrusted input to `Html::raw`.
- ❌ Duplicating markup to serve one section over XHR. ✅ `{% block %}` + `fragment` / `fragment_if`.
- ❌ Shipping only the binary. ✅ `resources/views` is read at runtime; deploy it beside the binary under the base path.
- ❌ Asserting shared data with `assert_view_*`. ✅ Those inspect only the data passed directly to `view(...)`; use `assert_see` for rendered HTML.
- ❌ Setting the title in both places and expecting the server one to win. ✅ `head::merge` server-side; Inertia's `<Head>` is for tags the server doesn't render.
- ❌ Leaving `ASSET_URL` set without the build on the CDN. ✅ Since 0.7.0 pages load Vite assets from it — upload `public/build` or unset it.

## Inertia

```rust
use laravel::inertia::{self, Page, props};

use crate::models::Post;

pub async fn show(post: Post) -> Page {
    inertia::render("Posts/Show", props! { post })
}
```

The component lives at `resources/js/pages/Posts/Show.tsx` and receives `post` directly.

Inertia support comes from the `inertia` Cargo feature, on by default. `inertia::render("Dashboard", ())`
renders a page with no props of its own, and `route.inertia("/about", "About")` registers one with no
handler at all.

### Middleware

```rust
use laravel::inertia::{self, Props, props};
use laravel::prelude::*;

pub struct HandleInertiaRequests;

impl inertia::Middleware for HandleInertiaRequests {
    async fn share(&self, _request: &Request) -> laravel::Result<Props> {
        Ok(props! {
            name => laravel::config().app.name.clone(),
        })
    }

    fn error_page(&self) -> Option<&str> {
        Some("Error")
    }
}
```

Register on the `web` group in `src/app.rs`:

```rust
.with_middleware(|middleware, _| {
    middleware.web(|web| {
        web.append(inertia::middleware(HandleInertiaRequests));
    });
})
```

Every trait method has a default, so override only what you need. The trait also customises the root
view (`root_view`) and the asset version (`version`), and `configure` adjusts history encryption.

### Root view

`resources/views/app.html`:

```html
<!DOCTYPE html>
<html lang="en">
    <head>
        <meta charset="utf-8">
        {{ vite_react_refresh() }}
        {{ vite("resources/js/app.tsx", "resources/js/pages/" ~ page.component ~ ".tsx") }}
        {{ inertia_head }}
    </head>
    <body>
        {{ inertia }}
    </body>
</html>
```

| Tag | Renders |
|---|---|
| `{{ inertia }}` | The mount element |
| `{{ inertia_head }}` | Page head metadata |
| `{{ page }}` | `component`, `props`, `url`, `version` |
| `{{ vite(..) }}` | Asset tags for Vite entries |
| `{{ vite_react_refresh() }}` | React Fast Refresh under the dev server |

The root view is a normal view: it sees data shared with every view and may extend a layout. To pass
data to the root view for one response without shipping it as an Inertia prop, chain `with_view_data`:

```rust
inertia::render("Dashboard", ()).with_view_data("theme", "dark")
```

Outside debug mode Laravel caches the root view and the Vite manifest at startup, so restart after
rebuilding frontend assets. For a different root template, override `root_view` and render through
the `RootPage` you're given:

```rust
use laravel::inertia::{self, RootPage};
use laravel::view::Html;

impl inertia::Middleware for HandleInertiaRequests {
    fn root_view(&self, page: &RootPage<'_>) -> laravel::Result<Html> {
        page.view("layouts.inertia").render()
    }
}
```

### Props

```rust
inertia::render(
    "Users/Show",
    props! { user, can_edit => true, "auth.permissions" => ["edit"] },
)
```

`props!` accepts bare variables (borrowed, still usable afterwards) and `name => value` pairs
(owned unless you pass `&value`). Quote keys that aren't Rust identifiers, including dot paths.
`if` / `else if` / `else` / `if let` blocks include props conditionally — a false branch **omits**
the prop rather than sending `null`. Any `Serialize` struct also works instead of `props!`.

```rust
inertia::render("Users/Show", props! {
    user,
    if user.is_admin {
        can_edit => true,
    }
    if let Some(team) = &user.team {
        team,
    }
})
```

### Deferred and visible props

`inertia::defer` omits the prop from the first response and fetches it in a background request right
after the page mounts. Callbacks run after the handler returns, so they cannot borrow handler locals:

```rust
inertia::render("Users/Show", props! {
    user,
    posts => inertia::defer(async move || {
        Post::query().filter(Post::user_id.eq(user_id)).get().await
    })
    .group("posts")
    .rescue(),
})
```

All deferred props share one follow-up request by default; `.group(..)` puts slower ones in a separate
parallel request, and `.rescue()` keeps one failing prop from blocking the rest. On the frontend, wrap
the content in `<Deferred data="posts" fallback={..}>`.

`inertia::optional` pairs with `<WhenVisible data="comments" fallback={..}>`, which uses an
`IntersectionObserver` and requests the prop when the element scrolls into view; `buffer={500}` starts
loading before it arrives.

### Prop helpers

| Prop | Behavior |
|---|---|
| `inertia::lazy(async \|\| { .. })` | Evaluated only when included in the response |
| `inertia::optional(..)` | Sent only when a partial reload requests it |
| `inertia::always(value)` | Sent in every response, even partial reloads that didn't ask |
| `inertia::merge(value)` | Appended to the client's existing value ("load more" lists) |
| `inertia::once(..)` | Resolved once and cached on the client; `.until(7.days())`, `.fresh_if(cond)` |
| `inertia::scroll_with(async \|\| { .. })` | Wraps a paginator for `<InfiniteScroll>`; `inertia::scroll(paginator)` for one already fetched |
| `inertia::on(&event)` | Live listener on every channel the event broadcasts on |
| `inertia::on_channel::<E>(channel)` | Live listener on one channel |
| `inertia::null()` | A `null` prop that shares the `Prop` type of the other branch |

`.when(condition, |prop| ..)` applies modifiers conditionally. Any prop callback may return
`laravel::Result` and use `?`; `or_abort` works inside callbacks too.

### Shared data

`share` runs on every request before the handler, is async, and returns `laravel::Result`, so it may
query the database. Keep it lean — every response carries it.

```rust
impl inertia::Middleware for HandleInertiaRequests {
    async fn share(&self, request: &Request) -> laravel::Result<Props> {
        let user: Option<User> = request.user().await?;

        Ok(props! {
            auth => json!({ "user": user }),
        })
    }
}
```

Guests get `null`. Because `share` reads the user before the handler runs, always redirect after
logging in or out. A shared value that is expensive or that the handler may change should be
`inertia::lazy` — clone the `Session` handle into the closure because the callback can't borrow
`request`.

### Links and prefetching

Use Inertia's `<Link>` instead of `<a>` to navigate without a full reload; pass `as="button"` when the
link uses a method other than `GET`:

```tsx
<Link href="/logout" method="post" as="button">Log out</Link>
```

`prefetch` fetches the destination on hover after 75 ms and caches it briefly. `prefetch="mount"`
prefetches as soon as the link mounts, and `cacheFor` sets how long the response is cached:

```tsx
<Link href="/dashboard" prefetch="mount" cacheFor="1m">Dashboard</Link>
```

A hover is not a click, so check `request.prefetch()` in the handler to skip side effects such as
view counters.

### Forms, errors, flash, redirects

Inertia's `<Form>` and `useForm` submit ordinary HTTP requests; the handler validates with `Valid<T>`
or `request.validate::<T>().await?`, saves, and returns a redirect. On failure Laravel redirects back
and fills the `errors` prop while keeping input intact. For an error the rules didn't catch, use
`invalid!`, which redirects back and populates `errors`:

```rust
invalid!(name => "This name is already in use.");
```

`inertia::flash` delivers a value in the page's `flash` field rather than its props, so it doesn't
reappear on the back button. Chain `flash` onto `render` to flash onto a page you're rendering
directly, or take `Inertia` as a handler argument to flash and redirect in one chain:

```rust
inertia::render("Users/Index", props! { users }).flash("toast", "Welcome back!")

pub async fn update(inertia: Inertia) -> HttpResponse {
    inertia.flash("toast", "User updated!").back()
}
```

Read them with `usePage().flash`; Inertia types flash values as `unknown`.

Redirect with `Redirect` as usual — Inertia turns `302` into `303` after `PUT`/`PATCH`/`DELETE`
automatically. An Inertia XHR cannot follow a redirect to another domain, so return
`inertia::location("https://..")` for external URLs or to force a full page reload.

### Polling

`usePoll` reloads the page on an interval in milliseconds and stops when the component unmounts. Pass
partial-reload options second, and an options object with `autoStart: false` to drive it by hand:

```tsx
const { start, stop } = usePoll(5000, { only: ["notifications"] }, { autoStart: false });
```

### Live props

A live prop refreshes whenever the page receives a matching broadcast event, by default through a
partial reload. Pass `inertia::on(&event)` to `.live(..)`:

```rust
#[derive(Event)]
#[event(broadcast(private = "orders.{order_id}"))]
pub struct OrderUpdated {
    pub order_id: i64,
}

Ok(inertia::render("Orders/Show", props! {
    order => inertia::lazy(async move || Order::find(order_id).await)
        .live(inertia::on(&OrderUpdated { order_id })?),
}))
```

`inertia::on` only reads the event's channel names and name; it does not dispatch. Call `.live(..)`
once per event to listen to several. Live props may be `defer`, `optional`, `once`, or `always` —
`merge` props can't be live.

`on_channel::<E>(Channel::private("orders")?)` listens on one channel, or subscribes without
constructing an event value; it uses the name generated by `#[derive(Event)]`, so an event that
overrides `broadcast_as` manually needs `inertia::on` instead. `.throttle(5.seconds())` changes the
default of at most one refresh per second, coalescing events received inside the interval.

The client needs Inertia `3.11` or later plus a transport on `createInertiaApp`'s `live` option
(`live: echo()` with `configureEcho({ broadcaster: 'reverb', namespace: false })` for React and
Reverb). Private and presence channels need channel authorization.

To avoid one partial-reload request per open tab, implement `broadcast_props` in a custom `Broadcast`
implementation, keyed by prop name, and Inertia updates those props from the payload directly:

```rust
impl Broadcast for OrderUpdated {
    fn broadcast_on(&self) -> laravel::Result<Vec<Channel>> {
        Ok(vec![Channel::private(format!("orders.{}", self.order_id))?])
    }

    fn broadcast_props(&self) -> laravel::Result<Value> {
        Ok(json!({ "order": { "id": self.order_id, "status": self.status } }))
    }
}
```

Every subscriber receives the same payload, so broadcast only values every subscriber may see. The
client sends its socket ID on each request, so `broadcast::event(event).to_others()` skips the tab
that triggered the change.

### Error pages

The component returned from `error_page` receives an `error` prop with the error's `status` and
`message` plus your shared props — treat shared props as optional, since any that fails to resolve is
omitted. API requests still get JSON, and debug-mode server failures still show the debug page. On
routes running `HandleInertiaRequests` it replaces HTML error views; because an unmatched URL runs no
route middleware, end `src/routes/web.rs` with `route.fallback(async || laravel::abort(404))`.

For a dedicated page per error type, register a renderer and render through `request.inertia()`, which
returns `None` outside the `web` group so `?` falls back to default rendering.

An expired form fails CSRF before `HandleInertiaRequests` runs, so Laravel renders the built-in `403`
page in a modal. A `TokenMismatch` renderer that checks the `X-Inertia` header and returns
`Redirect::back().status(303)` is a smoother path; all three parts matter — the narrow target, the
`X-Inertia` check, and the explicit `303` (the `302`→`303` conversion hasn't run yet). Use
`Redirect::with` to flash the notice and read `status` in `share`. Alternatively listen for Inertia's
`httpException` event and check the `x-csrf-error: token-mismatch` header.

### History encryption

```rust
impl inertia::Middleware for HandleInertiaRequests {
    fn configure(&self, config: inertia::Config) -> inertia::Config {
        config.encrypt_history(true)
    }
}
```

Then call `inertia::clear_history()?` on logout so the back button can't decrypt earlier pages. For
selected pages only, chain `.encrypt_history(true)` onto `inertia::render`. It relies on the Web
Crypto API, so it works only over HTTPS and on `localhost`.

### Asset versioning

By default the version is a hash of the Vite build manifest; a mismatch triggers a full reload on the
user's next visit. Override `version` on the middleware to supply your own.

### SSR

```ini
INERTIA_SSR=true
```

```shell
npm run build:ssr
node bootstrap/ssr/app.js
```

SSR is off by default. Vite renders on demand in local development; in production build the bundle and
run the server beside the binary. Outside debug mode Laravel checks for the bundle only once at
startup. If the SSR server is unreachable or a page fails, Laravel falls back to client-side rendering.

### Inspecting requests with DevTools

Set `INERTIA_DEVTOOLS_ENABLED=true`, restart, open the app on `localhost`/`127.0.0.1`, and use the
**Inertia** tab. Laravel records only when `APP_ENV=local` and the browser connects over loopback; it
keeps recent entries in memory and records neither request bodies nor credential headers. Run the Vite
dev server for client-side details such as visit grouping. Through a tunnel or remote dev host, list
allowed hosts in `INERTIA_DEVTOOLS_HOSTS` (comma-separated; `*.example.com` matches subdomains) and
Laravel records them from any address when `APP_ENV=local` (0.4.0).

### Testing pages

```rust
app.get("/users/1")
    .await
    .assert_inertia()
    .component("Users/Show")
    .has("user")
    .equals("user.name", "Taylor")
    .missing("user.password");
```

Prop paths support dot notation (`users.0.name`). `component(..)` also verifies the page file exists in
`resources/js/pages`, so a typo fails the test.

| Assertion | Asserts |
|---|---|
| `component(name)`, `url(url)`, `version(version)` | The page's component, URL, or asset version |
| `has(path)`, `missing(path)` | A prop exists, or doesn't |
| `has_any(&[..])` | At least one of the listed props exists |
| `equals(path, value)` | A prop's value (object key order ignored) |
| `satisfies(path, \|value: T\| ..)` | The prop deserializes as `T` and satisfies the closure |
| `contains(path, item)` | A list item or object value equals `item` in full |
| `has_count(path, count)`, `has_count_in(path, 1..=3)` | How many items a list or object prop holds |
| `deferred(group, &[..])` | The props deferred in a group |
| `flash(path, value)`, `has_flash(path)`, `missing_flash(path)` | The page's flash data |
| `scope`, `first`, `each` | Props inside a nested object or list item |

`scope`, `first`, and `each` take a closure whose paths are relative to the scoped prop. A scoped
closure fails if any prop inside goes unasserted; end with `etc()` to allow the rest:

```rust
app.get("/posts")
    .await
    .assert_inertia()
    .has_count("posts", 2)
    .first("posts", |post| {
        post.equals("title", "Hello")
            .satisfies("views", |views: u64| views > 10)
            .scope("author", |author| author.equals("name", "Taylor").etc())
    })
    .each("posts", |post| post.has("id").missing("author.email").etc());
```

`reload_only(&[..])`, `reload_except(&[..])`, and `reload()` request a partial reload reusing the
original request's headers, cookies, and authenticated user. `load_deferred_props()` simulates the
browser fetching all deferred props, and `load_deferred_groups(&["sidebar"])` fetches named groups:

```rust
let page = app.get("/dashboard").await.assert_inertia();

page.missing("stats").deferred("default", &["stats"]);
page.load_deferred_props().await.has("stats.visits");
page.load_deferred_groups(&["sidebar"]).await.has("teams");
```

## Views

```rust
use laravel::prelude::*;
use laravel::view::View;

pub async fn show() -> View {
    view("greeting", data! { name => "James" })
}
```

```html
<!-- resources/views/greeting.html -->
<html>
    <body>
        <h1>Hello, {{ name }}</h1>
    </body>
</html>
```

A view is an `.html` file under `resources/views`, named by its path without the extension. For a
view with no data pass `()`: `view("about", ())`. Static pages skip the handler entirely with
`route.view("/about", "about")`.

Nested directories use dot notation: `resources/views/admin/profile.html` is `admin.profile`, and
templates reference other nested views the same way.

`laravel::view::exists("admin.profile")` checks application and package views before you render.
`render()` returns an `Html` value you can convert with `into_string()` when the markup is needed
outside an HTTP response:

```rust
let html = view("reports.summary", data! { month => "October", orders => 42 }).render()?;

storage::put("reports/october.html", html.into_string()).await?;
```

`data!` takes bare variables and `name => value` pairs. Any `Serialize` struct works instead — useful
when several handlers render one view, because the compiler then checks every handler supplies the
fields.

### Sharing data

Sharing data globally, in `src/app.rs`:

```rust
.with_views(|views, config| {
    views.share("support_email", config.mail.from.email());
})
```

A package shares through `app.views().share(..)` in its service provider's `register`. Per-request data
goes through `laravel::view::share("user", user)` inside a middleware — only views rendered during that
request see it:

```rust
#[middleware]
pub async fn share_user(request: Request, next: Next) -> laravel::Result<Response> {
    let user: Option<User> = request.user().await?;

    laravel::view::share("user", user);

    Ok(next.run(request).await)
}
```

Precedence for a repeated name: data passed directly to `view(...)`, then request-shared data, then
globally shared data.

### Passing markup

Templates escape everything they output, so wrap trusted HTML in `Html::raw` and pass it with
`with_html`, which replaces any data of the same name:

```rust
let body = Html::raw(markdown::to_html(&post.body));

view("posts.show", data! { post }).with_html("body", body)
```

`markdown::to_html` escapes raw HTML inside the Markdown input, which makes that example safe even for
user-authored posts. Never hand untrusted input to `Html::raw` unescaped — it can allow XSS.

Since 0.4.0, `with_value("name", minijinja::Value)` passes a dynamic MiniJinja value (e.g. an
`Object` whose `call_method` computes properties on demand, so templates can call
`{{ entry.url('blog') }}`) directly to the template, bypassing JSON serialization. It takes
precedence over data/markup of the same name and isn't visible to `assert_view_has`.

### Fragments

Mark a section with `{% block results %}` and render just that block with `fragment`:

```rust
Ok(view("users.index", data! { users }).fragment("results"))
```

`fragment_if(condition, "results")` renders the whole page or only the block, so one handler serves
both full loads and XHR updates. Any named block can be rendered as a fragment, including in layouts.

### Reloading and deploying

In debug mode Laravel reloads templates from disk on every render, so edits appear on refresh. Outside
debug mode each view is compiled on first render and cached until the application restarts.

Views are read from `resources/views` at runtime rather than baked into the binary, so deploy that
directory beside the compiled binary under the application's base path.

### Views from packages

A package embeds its templates with `laravel::embed!` and registers them under a namespace:

```rust
app.views().namespace("billing", laravel::embed!("resources/views"));
```

`billing::invoice` then resolves to the package's `resources/views/invoice.html`. Override it by
placing `resources/views/vendor/billing/invoice.html`, which is checked first. `namespace` also
accepts a directory path, so `views.namespace("mail", "resources/mail")` keeps some application views
outside `resources/views`.

### Other template engines

`.html` renders through MiniJinja. For another extension, implement `laravel::view::Engine` (a
`render(&Template<'_>) -> laravel::Result<Html>` method) and register it with
`app.views().engine("md", Markdown)`. Any view with that extension then renders through your engine.

### Testing views

```rust
app.get("/users")
    .await
    .assert_view_is("users.index")
    .assert_view_has("users.0.name", "Taylor")
    .assert_view_where("users", |users: Vec<User>| users.len() == 1);
```

`assert_view_has`, `assert_view_missing`, `assert_view_present`, and `assert_view_where` support dot
notation and inspect the data passed directly to `view(...)` — not data shared globally. To assert on
the rendered HTML itself, use `assert_see`.

## Templates

Views use Jinja syntax rendered by MiniJinja (the `minijinja` feature, on by default). Every view also
gets `app_name` and `app_url` from `APP_NAME` and `APP_URL`; a handler value of the same name wins.

### Displaying data

Every value output with `{{ .. }}` is HTML-escaped. `None` outputs nothing, and booleans output as
`true`/`false`, which suits `aria-expanded="{{ open }}"`. Lists and maps render in debug form
(`["a", "b"]`) — apply `join` for readable text.

Referencing or looping over a variable that wasn't passed is an error, not an empty string. Use
`is defined`, remembering that it treats `None` as defined:

```html
{% if user is defined and user is not none %}
    Hello, {{ user.name }}
{% endif %}
```

A plain `{% if user %}` is also false for empty strings, zero, and empty lists. `default` supplies a
fallback: `{{ title|default(app_name) }}`.

`{{ post.body_html|safe }}` skips escaping — only for trusted HTML; prefer `with_html`. The `js` filter
encodes a value for `<script>` and quoted attributes (`x-data="{ points: {{ points|js }} }"`); never use
`tojson` in a double-quoted attribute because it doesn't escape double quotes.

`{% raw %}..{% endraw %}` outputs `{{ .. }}` untouched for frontend libraries that use the same
syntax, and `{# .. #}` comments never reach the HTML.

### Expressions

Strings accept single or double quotes; lists and maps use JSON-like syntax. Fields use dots, or
brackets when the key isn't an identifier; list items use indexes (negative counts from the end) and
slices use ranges:

```html
{{ user["first-name"] }} {{ orders[-1].number }} {{ items[1:3]|join(", ") }}
```

| Operators | Meaning |
|---|---|
| `+` `-` `*` `/` `%` | Arithmetic; `10 / 4` is `2.5` |
| `//` `**` | Floor division and exponentiation |
| `==` `!=` `<` `<=` `>` `>=` | Comparison |
| `and` `or` `not` | Boolean logic |
| `in` | Membership in a list, string, or map |
| `~` | String concatenation |
| `x if condition else y` | Inline conditional |
| `x is test` | A value test |
| `x\|filter` | A filter |

### Control structures

`{% if %}` / `{% elif %}` / `{% else %}` / `{% endif %}`, with `not` to negate.

Value tests follow `is` / `is not`:

| Test | Passes when the value |
|---|---|
| `defined`, `undefined` | Was or wasn't passed to the view |
| `none` | Is `None` |
| `true`, `false`, `boolean` | Is `true`, `false`, or either boolean |
| `odd`, `even`, `divisibleby(n)` | Is odd, even, or a multiple of `n` |
| `number`, `integer`, `float`, `string` | Has that type |
| `sequence`, `mapping`, `iterable` | Is a list, map, or any iterable |
| `startingwith(text)`, `endingwith(text)` | Starts or ends with the text |
| `in(list)` | Appears in the list |
| `eq`, `ne`, `lt`, `le`, `gt`, `ge` | Compare, useful inside `selectattr` |
| `safe` | Is already trusted HTML |

`{% for %}` takes an optional `{% else %}` branch for the empty case, `|items` to iterate a map's keys
and values, an inline `if` filter on the loop, `{% continue %}`, and `{% break %}`.

| `loop` property | Description |
|---|---|
| `loop.index`, `loop.index0` | Current iteration from 1, or index from 0 |
| `loop.revindex`, `loop.revindex0` | Remaining iterations |
| `loop.first`, `loop.last` | Whether this is the first or last iteration |
| `loop.length` | Total items |
| `loop.previtem`, `loop.nextitem` | Neighbours (undefined at the boundaries) |
| `loop.cycle(..)` | Cycles through its arguments |
| `loop.changed(..)` | Whether its argument changed since the previous iteration |

`{% set %}` assigns locally, and the block form captures markup
(`{% set greeting %}..{% endset %}`). `{% with heading = ".." %}` scopes variables to a block. Assignments
inside a loop don't persist across iterations — accumulate on a `namespace` instead.

### Layouts and includes

`{% extends "layouts.app" %}` plus `{% block content %}..{% endblock %}`. A block the child doesn't
override keeps the layout's default, and `{{ super() }}` keeps the layout's content and appends to it.
Layouts may extend other layouts.

`{% include "partials.nav" %}` inherits every variable; wrap it in `{% with .. %}` to add scoped ones,
and add `ignore missing` to skip a file that doesn't exist.

### Components with macros

```html
{% macro button(label, type="button", variant="primary") %}
    <button type="{{ type }}" class="button button-{{ variant }}">{{ label }}</button>
{% endmacro %}
```

`{% import "components" as ui %}` then `{{ ui.button("Save", type="submit") }}`, or
`{% from "components" import button, card %}` for bare names. `{% call ui.card("Orders") %}..{% endcall %}`
passes inner markup, rendered where the macro outputs `{{ caller() }}`.

Components accept arbitrary attributes as an `attrs={}` map rendered with `attributes(attrs)`. `merge`
sets defaults: `class` and `style` merge with the caller's values, any other caller attribute overrides
its default. For names that aren't identifiers, pass a map as `merge`'s first argument:

```html
<button {{ attributes(attrs).merge(
    type="button",
    class=["btn", {"btn-primary": variant == "primary"}]
) }}>
```

`attributes` escapes strings and numbers; `true` renders a bare attribute, while `false`, `none`, and
missing omit it. `class` accepts lists and conditional maps. Attributes also offer `only(..)`,
`except(..)`, `has(name)`, and `get(name)`.

### Laravel helpers

| Helper | Does |
|---|---|
| `{{ vite("resources/js/app.tsx") }}` | Asset tags; list every entry in `input` in `vite.config.ts`; served from `ASSET_URL` when set (0.7.0) |
| `{{ vite_react_refresh() }}` | React Fast Refresh; place it before `vite(...)` |
| `{{ route("posts::show", post) }}` | URL for a handler path as printed by `route:list` |
| `{{ url("/about") }}` | Absolute URL for a path |
| `{{ vendor_asset("inspire", "inspire.css") }}` | Asset shipped by a package |
| `{{ head() }}` | Rendered head metadata |
| `{{ csrf_field() }}` / `{{ csrf_token() }}` | Hidden CSRF input / raw token |
| `{{ error("title") }}` | First validation error for a field (falsy when none) |
| `{{ old("title", "") }}` | Previous input; never returns password fields |
| `{{ session("status") }}` | Session value, or `none` |
| `{{ __("Welcome back, :name!", name=user.name) }}` | Translated text from `lang/<locale>.json` (0.5.0); escaped like any value. See `references/localization.md` |
| `{{ trans_choice(count, ":count comment", ":count comments") }}` | Pluralized translation (0.5.0) |

`route` fills `{placeholders}` positionally, from a map or model's `id` (or the named column for
`{post:slug}`), or by keyword arguments, which append to the query string when no placeholder matches:

```html
{{ route("posts::index") }}                  {# http://localhost/posts #}
{{ route("posts::show", post) }}             {# http://localhost/posts/1 #}
{{ route("posts::index", page=2) }}          {# http://localhost/posts?page=2 #}
```

An ambiguous trailing path fails with an error listing the matches, so include more of the module path.
Template strings aren't compiler-checked, so renaming a handler breaks any template naming it — cover
your views with HTTP tests.

Forms posting to `web` routes need `csrf_field()`; add a hidden `_method` field for `PUT`, `PATCH`, and
`DELETE`. `error(..)` and `old(..)` take dot notation for nested fields, `old` never returns passwords,
and every view receives an `errors` map for summaries and per-field loops. On a page with several
forms, pass `form="login"` to read that form's errors.

`csrf_token()`, `csrf_field()`, and `session(..)` need a session and work only in views rendered for
`web` routes.

### Filters

Filters chain left to right with `|`. The common ones:

| Group | Filters |
|---|---|
| Strings | `upper`, `lower`, `title`, `capitalize`, `trim`, `replace(from, to)`, `split(sep)`, `lines`, `format(..)`, `urlencode` |
| Lists | `length`/`count`, `join(sep)`, `first`, `last`, `min`, `max`, `sum`, `sort`, `reverse`, `unique`, `map(attribute=..)`, `select(test)`, `reject(test)`, `selectattr(field)`, `rejectattr(field)`, `groupby(field)`, `batch(size)`, `slice(count)` |
| Numbers | `round(precision)`, `abs`, `int`, `float` |
| Dates | `date(format)`, `for_humans`, `compact_for_humans` |
| Maps | `items`, `dictsort` |
| Other | `default(value)`/`d(value)`, `safe`, `escape`/`e`, `js`, `tojson`, `pprint` |

`selectattr` keeps items whose field is truthy or passes a test —
`users|selectattr("role", "eq", "admin")` — and pairs with `rejectattr`.
`{{ users|selectattr("active")|map(attribute="email")|join(", ") }}` composes all three.

`date` formats in UTC unless you pass `tz=`; `for_humans` measures from `laravel::now()` and
`compact_for_humans` abbreviates the unit (`3m ago`).

### Custom filters and functions

Register them inside `with_views` in `src/app.rs`; each is a plain Rust function or closure:

```rust
.with_views(|views, _| {
    views.minijinja(|environment| {
        environment.add_filter("money", |cents: i64| {
            format!("${}.{:02}", cents / 100, cents % 100)
        });

        environment.add_function("year", || laravel::now().year());
    });
})
```

```html
{{ order.total|money }} &copy; {{ year() }}
```

A package registers the same way via `app.views().minijinja(..)` in `register`. MiniJinja is re-exported
at `laravel::view::minijinja`, and `minijinja-contrib` adds filters like `truncate` and `wordcount`.

Built-in functions: `range(stop)` / `range(start, stop, step)`, `dict(..)`, `namespace(..)`, and
`debug()`, which prints every variable in scope.

### Serving assets from a CDN

Since 0.7.0 `ASSET_URL` is honored at runtime: pages load their built Vite assets from that URL.
Set it both where you run `npm run build` and where the application runs, upload `public/build` to
the CDN as `/build`, and keep the manifest on your server too:

```ini
ASSET_URL=https://cdn.example.com
```

Pages then load each file from the CDN (`https://cdn.example.com/build/assets/app-4f2a.js`), and
the CDN must allow cross-origin requests from your application. Before deploying, upload
`public/build` or remove `ASSET_URL` — earlier versions ignored it at runtime.

### CSP nonces

Generate a per-request token, register it, and allow it in the response header:

```rust
#[middleware]
pub async fn csp_headers(request: Request, next: Next) -> Response {
    let nonce = laravel::str::random(32);

    view::use_csp_nonce(&nonce);

    let response = next.run(request).await;

    response.with_header(
        "content-security-policy",
        format!("script-src 'nonce-{nonce}' 'strict-dynamic'; style-src 'nonce-{nonce}'"),
    )
}
```

Once set, every tag `vite(...)` and `vite_react_refresh()` emit carries `nonce="..."`, as do Laravel's
built-in error pages. For an inline script in a template, output `{{ csp_nonce() }}`; in a handler or
middleware `view::csp_nonce()` returns it as an `Option<String>`.

For subresource integrity, install `vite-plugin-manifest-sri` and add `manifestSRI()` to
`vite.config.ts`; after the next build every `vite(...)` tag carries its file's `integrity`. The dev
server omits it because files change on save.

### Whitespace control and debugging

A `-` inside a delimiter strips whitespace on that side (`{%- for .. %}`, `{%- endfor %}`). A template
that fails to render is a server error; in debug mode the error page highlights the file, line, and
surrounding source. Output `{{ debug() }}` to inspect every available variable.

## Head metadata

```rust
use laravel::head::{self, Head, OgImage, OgType};

head::merge(
    Head::new()
        .title("Hello World")
        .description("The first post.")
        .og_type(OgType::Article)
        .og_image(OgImage::new("https://example.com/hero.jpg").alt("A sunrise").size(1200, 630)),
);
```

`Head` covers title, description, canonical URL, robots, Open Graph, Twitter cards, icons,
resource hints, alternates, feeds, custom tags, and JSON-LD. Layouts render it with `{{ head() }}`
or `{{ inertia_head }}`; call `head::merge` before the handler returns, because the head renders
alongside the view. `merge` accepts anything implementing `Into<Head>`, so `impl From<&Product> for Head`
lets you pass a model reference directly.

Precedence, lowest to highest: app name as title → app defaults → route head → handler/middleware
merge → error-page status reason → app error metadata. Single values: highest wins. Repeatable
values are keyed, so the same key replaces in place; a page's Open Graph images, videos, and audio
replace the global defaults rather than joining them.

### Defaults and titles

```rust
.with_head(|head, config| {
    head.defaults(
        Head::new()
            .description("Build something great.")
            .canonical()
            .og_type(OgType::Website)
            .og_site_name(&config.app.name)
            .twitter_card(TwitterCard::SummaryLargeImage),
    );
})
```

`canonical()` uses the current URL without its query string; `canonical_with_query(["page"])` keeps
listed parameters, and `canonical_url("/products/1")` points elsewhere.

Titles pass through a template where `%s` is the page title, defaulting to `%s · {app name}`. A title
set in global defaults renders as written. `title_template(..)` customises the template globally or per
route group; `exact_title(..)` bypasses it for one page.

### Error pages

Error pages use their status reason as the title by default. `head.errors(..)` sets metadata for all
error pages and `head.error(status, ..)` for one:

```rust
head.errors(Head::new().robots([Robots::NoIndex, Robots::Follow]));

head.error(404, Head::new().description("The page you are looking for could not be found."));
```

Error metadata overrides route and handler metadata and applies to error views, the Inertia error page,
and custom renderers. Error pages omit the canonical link unless their metadata sets one.

### Routes and pages

Attach static metadata to a route, group, or resource route with `with_head`; the most specific layer
wins, so a route overrides its group and an inner group overrides an outer one. For request-dependent
metadata call `head::merge`, possibly several times — later calls override earlier ones.
`hidden_from_robots()` is the shorthand for the drafts case (`if product.published_at.is_none() { .. }`).

### Open Graph and Twitter

`.og_type`, `.og_image`, `.og_site_name`, `.twitter_card`, plus the explicit overrides `og_title`,
`og_description`, `twitter_title`, `twitter_description`, and `twitter_image`. Once a page has any
Open Graph tag, `og:title` and
`og:description` fall back to the page's title and description; once it has a Twitter tag, Twitter tags
fall back to the Open Graph values. Explicitly set values always win. Relative image paths are expanded
to absolute URLs because social crawlers require full URLs.

### Icons, hints, and other tags

```rust
head.defaults(
    Head::new()
        .theme_color("#ffffff")
        .theme_color_for(Media::Dark, "#111827")
        .icon(Icon::new("/favicon.svg").mime(ImageType::Svg))
        .apple_touch_icon(Icon::new("/apple-touch-icon.png").sizes("180x180"))
        .manifest("/site.webmanifest")
        .preconnect("https://fonts.bunny.net")
        .preload("/fonts/inter.woff2", Preload::Font)
        .alternate("fr", "https://example.com/fr/about")
        .feed(Feed::atom("/feed.atom").title("Laravel Atom"))
        .meta("format-detection", "telephone=no")
        .link(Link::new("search", "/opensearch.xml").attr("type", "application/opensearchdescription+xml")),
);
```

`meta` and `link` cover any tag without a dedicated method — the guide says to reach for them rather
than look for a specialised helper. `robots([..])` takes `Robots` values, shown in the guide as
`Robots::None`, `Robots::NoIndex`, and `Robots::Follow`.

`paginated(&paginator)` keeps the paginator's `page`/`cursor` parameter in the canonical URL and emits
`rel="prev"`/`rel="next"` when neighbours exist. Building links by hand instead means setting
`canonical_with_query(["page"])`, `prev_page`, and `next_page`.

### Structured data

`.schema(..)` emits JSON-LD. `laravel::head::schema` ships builders for `Article`, `BlogPosting`,
`Product`, `Offer`, `Brand`, `Breadcrumbs`, `Faq`, `Organization`, `Person`, `WebPage`, and `WebSite`:

```rust
head::merge(
    Head::new()
        .schema(
            Product::new().name("Running shoes").offers(
                Offer::new().price(49.99).currency("USD").availability(Availability::InStock),
            ),
        )
        .schema(Breadcrumbs::new().item("Home", "https://example.com")),
);
```

Other types use `Thing::new("Recipe").set("name", "Pancakes")`, or implement `Schema` for a `Serialize`
struct. Omit empty fields: in debug mode an empty value fails to render and names the field path; in
production Laravel logs a warning and omits the schema.

### Testing the head

`assert_head()` inspects either an HTML view's `<head>` or an Inertia page's `head` prop:

| Assertion | What it checks |
|---|---|
| `title(text)` | A single `<title>` with the given text |
| `meta(name, content)` | A `<meta>` with that `name` or `property` and content |
| `link(rel, href)` | A `<link>` with that `rel` and URL |
| `schema(type)` | A JSON-LD schema with that `@type` |
| `has(key)`, `missing(key)` | A tag matching the key exists or is absent |

A partial reload omits the `head` prop, so reload and assert `missing("head")`.

Guides: <https://laravel.com/rust/docs/inertia> ·
<https://laravel.com/rust/docs/views> ·
<https://laravel.com/rust/docs/templates> ·
<https://laravel.com/rust/docs/head>
