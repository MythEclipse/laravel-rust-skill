> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Views, Inertia, templates, head, and images

Official guides: `inertia`, `views`, `templates`, `head`, `images`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Building HTML strings in a handler. ✅ Templates in `resources/views`; the handler gathers data.
- ❌ Passing a file path or extension to `view(..)`. ✅ Dotted name: `admin.profile` is `resources/views/admin/profile.html`.
- ❌ Calling `inertia::render` on a route outside `web`. ✅ It needs `HandleInertiaRequests`; elsewhere it's a server error.
- ❌ Sending a model straight into props without checking fields. ✅ Every prop is visible in the browser — `#[serde(skip)]` private fields (`PasswordHash`/`RememberToken` can't serialize at all).
- ❌ Prop keys in the wrong case. ✅ Keys keep exactly the casing you write; write `canEdit => can_edit` when the frontend wants camelCase.
- ❌ A `null` branch beside a prop helper. ✅ Use `inertia::null()` so both branches share one `Prop` type.
- ❌ A missing view or variable at runtime. ✅ It is a `500`; in debug mode the error points at the template file and line.
- ❌ Expecting SSR to be on. ✅ `INERTIA_SSR=true`, `npm run build:ssr`, then `node bootstrap/ssr/app.js` — the bundle must exist before startup outside debug.

## Inertia

```rust
use laravel::inertia::{self, Page, props};

use crate::models::Post;

pub async fn show(post: Post) -> Page {
    inertia::render("Posts/Show", props! { post })
}
```

The component lives at `resources/js/pages/Posts/Show.tsx` and receives `post` directly.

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

Every trait method has a default, so override only what you need. `configure` adjusts history
encryption and other settings.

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

Prop helpers: `inertia::defer(async { .. })` (fetched in a background request after mount),
`inertia::lazy`, `inertia::once`, `inertia::optional`, `inertia::on` (live), `inertia::null()`.

### Forms, errors, flash

Validation errors arrive in the `errors` prop; `Redirect::back().with("status", "..")` flashes a
message. Inertia turns `302` into `303` after `PUT`/`PATCH`/`DELETE` automatically. Call
`inertia.clear_history()` on logout so the back button can't reveal a cached page.

### SSR

```ini
INERTIA_SSR=true
```

```shell
npm run build:ssr
node bootstrap/ssr/app.js
```

If the SSR server is unreachable or a page fails, Laravel falls back to client-side rendering.
Enable DevTools with `INERTIA_DEVTOOLS_ENABLED=true` (records only when `APP_ENV=local` over
loopback).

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

Sharing data globally, in `src/app.rs`:

```rust
.with_views(|views, config| {
    views.share("support_email", config.mail.from.email());
})
```

Per-request data goes through `laravel::view::share("user", user)` inside a middleware — only
views rendered during that request see it.

## Templates

Views use Jinja syntax rendered by MiniJinja (the `minijinja` feature, on by default). Every value
is HTML-escaped automatically.

- `{{ value }}` escapes; `{{ value|safe }}` doesn't — never mark user data safe.
- `{% if %}`, `{% elif %}`, `{% else %}`, `{% endif %}`, `{% for %}` with `loop.index`,
  `loop.first`, `loop.last`.
- `{% extends "layouts.app" %}` + `{% block content %}..{% endblock %}` for layouts;
  `{% include "partials.nav" %}` for partials.
- `{% macro field(name) %}..{% endmacro %}` + `{% import %}` for components.
- Filters: `upper`, `lower`, `title`, `capitalize`, `trim`, `length`, `default`, `join`,
  `replace`, `truncate`, `round`, `abs`, `first`, `last`, `sort`, `reverse`, `escape`, `safe`,
  `urlencode`, `json`.

Laravel helpers available in templates:

| Helper | Does |
|---|---|
| `{{ vite("resources/js/app.tsx") }}` | Asset tags |
| `{{ route('name', params) }}` / `{{ url('/path') }}` | URLs |
| `{{ head() }}` | Rendered head metadata |
| `{{ csrf_field() }}` | Hidden CSRF input |
| `{{ error('title') }}` | First validation error for a field |
| `{{ old('title', '') }}` | Previous input |
| `{{ session('status') }}` | Session value |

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
or `{{ inertia_head }}`.

Precedence, lowest to highest: app name as title → app defaults → route head → handler/middleware
merge → error-page status reason → app error metadata. Single values: highest wins. Repeatable
values are keyed, so the same key replaces in place.

## Images

`laravel::image` handles image loading and resizing; see the guide for the supported formats and
the pipeline API.

Guides: <https://laravel.com/rust/docs/inertia> ·
<https://laravel.com/rust/docs/views> ·
<https://laravel.com/rust/docs/templates> ·
<https://laravel.com/rust/docs/head> ·
<https://laravel.com/rust/docs/images>
