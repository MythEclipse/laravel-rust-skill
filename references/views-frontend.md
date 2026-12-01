> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Views & Frontend

Modules: `laravel::view`, `laravel::inertia`, `laravel::head`, `laravel::embed` (macro `embed!`).

## Patterns ✅ / Anti-Patterns ❌

- ✅ Keep HTML in templates under `resources/views`, gather data in handlers. ❌ Build HTML strings in Rust handlers.
- ✅ Dotted view names map to directories: `users.index` is `resources/views/users/index.html`. ❌ Pass file paths or extensions to `view(...)`.
- ✅ Enable `minijinja` for the built-in `.html` engine (Jinja syntax). ❌ Expect `.html` views to render without the feature.
- ✅ Share cross-page data via `share` / `ViewConfig::share`; page data via `data!`. ❌ Repeat the same prop in every handler.
- ✅ Inertia handlers return `Page` from `inertia::render`. ❌ Hand-write Inertia JSON responses.
- ✅ Add per-page `<head>` tags with `head::merge(...)` in the handler; ❌ hardcode titles per route in layouts.
- ✅ Let the package embed runtime files with `embed!`. ❌ Assume dependency source files exist next to a deployed binary.

## API surface

`laravel::view`:

- `view(name, data) -> View` — render a view by dotted name.
- `data!` — macro that builds the data a view displays.
- `share` / `ViewConfig::share` — data for every view.
- `vite()` — renders Vite's asset tags.
- `Engine` trait — register other template languages via `ViewConfig`; built-in engine `MiniJinja` renders `.html` files, needs the `minijinja` feature.

https://docs.rs/laravel-rust/0.1.1/laravel/view/index.html

`laravel::inertia`:

- `Middleware` trait — `async fn share(&self, &Request) -> laravel::Result<Props>`; shares props with every page and configures pages.
- `inertia::middleware(...)` — append it to the `web` middleware group.
- `render`, `flash`, `location` — functions handlers call directly; take the request's `Inertia` as a handler argument for anything else.
- Props helpers: `props!`, `lazy`, `defer`; `on` makes a prop live.
- `Page` — handler return type.

https://docs.rs/laravel-rust/0.1.1/laravel/inertia/index.html

`laravel::head`:

- `Head` — title, description, canonical URL, robots, Open Graph and Twitter tags, icons, resource hints, alternates, feeds, custom tags, JSON-LD. Builders in docs: `Head::new().title(..).og_type(OgType::Article).og_image(OgImage::new(..).alt(..).size(1200, 630))`.
- `head::merge(head)` — add to the current request's head; `head::render` renders it; layouts render the result with `{{ head() }}`. Defaults: `ApplicationBuilder::with_head`, `Route::with_head`.
- Layer precedence (lowest → highest): app name as title → app defaults → route head → handler/middleware merge → error-page status reason as title → app error metadata. Single values: highest layer wins. Repeatable values are keyed: same key replaces in place.

https://docs.rs/laravel-rust/0.1.1/laravel/head/index.html

`laravel::embed`:

- `embed!` — compiles files (e.g. a package's views and assets) into the binary, so a deployed application still has them. No signature example on the page beyond the macro name.

https://docs.rs/laravel-rust/0.1.1/laravel/macro.embed.html

## Worked example

Render a view (`no_run` example, verbatim):

```rust
use laravel::view::{View, data, view};

async fn index() -> View {
    let users = vec!["Taylor", "Abigail"];

    view("users.index", data! { users })
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/view/index.html

Its template, extended from a layout (verbatim):

```html
{% extends "layouts.app" %}

{% block content %}
  <ul>
    {% for user in users %}
      <li>{{ user }}</li>
    {% endfor %}
  </ul>
{% endblock %}
```

https://docs.rs/laravel-rust/0.1.1/laravel/view/index.html

Inertia middleware + page (verbatim; the `share` example is a plain compile-checked block, `render` is `no_run`):

```rust
use laravel::http::{MiddlewareConfig, Request};
use laravel::inertia::{self, Props, props};

pub struct HandleInertiaRequests;

impl inertia::Middleware for HandleInertiaRequests {
    async fn share(&self, _request: &Request) -> laravel::Result<Props> {
        Ok(props! { name => laravel::config().app.name.clone() })
    }
}

fn configure(middleware: &mut MiddlewareConfig) {
    middleware.web(|web| {
        web.append(inertia::middleware(HandleInertiaRequests));
    });
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/inertia/index.html

```rust
use laravel::inertia::{self, Page, props};

pub async fn show() -> Page {
    inertia::render("Users/Show", props! { name => "Taylor" })
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/inertia/index.html

Head merged into a handler (`no_run` example, verbatim):

```rust
use laravel::head::{self, Head, OgImage, OgType};
use laravel::view::{View, view};

pub async fn show() -> View {
    head::merge(
        Head::new()
            .title("Hello World")
            .description("The first post.")
            .og_type(OgType::Article)
            .og_image(OgImage::new("https://example.com/hero.jpg").alt("A sunrise").size(1200, 630)),
    );

    view("posts.show", ())
}
```

https://docs.rs/laravel-rust/0.1.1/laravel/head/index.html

## Configuration

Feature flags (docs.rs feature page; `inertia` and `minijinja` are the crate's two default features):

- `inertia` (default) — enables `laravel::inertia`; pulls `inertia-laravel-rust ^0.1.0` and the `inertia` feature of the sub-crates.
- `minijinja` (default) — enables the built-in `MiniJinja` engine for `.html` views; pulls `minijinja ^2`. The `view` docs state the engine "needs the `minijinja` feature".
- No feature flags are documented for `head` or `embed` on the fetched pages.

Inertia runtime behavior (from module docs):

- First visit renders the root view `app` at `resources/views/app.html`; assets come from Vite; the asset version is a hash of Vite's build manifest.
- SSR: on when `config::inertia::Inertia::ssr` is set, e.g. `INERTIA_SSR=true`.

https://docs.rs/laravel-rust/0.1.1/laravel/inertia/index.html

No env vars or config flags are documented on the fetched `view`, `head`, or `embed` pages; templates live under `resources/views` and engines are registered through `ViewConfig` (patterns above, `[derived from documented signatures]`).
