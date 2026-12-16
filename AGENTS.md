This is a web application written using the Phoenix web framework.

## Project guidelines

- Use `mix precommit` alias when you are done with all changes and fix any pending issues
- Use the already included and available `:req` (`Req`) library for HTTP requests, **avoid** `:httpoison`, `:tesla`, and `:httpc`. Req is included by default and is the preferred HTTP client for Phoenix apps

### Typography

Type tokens are defined in `assets/css/app.css` (search "TYPE TOKENS"). Each carries weight, tracking and leading together; size stays on the element via responsive `text-*` classes.

- Headings use one token: `type-display` (hero / page title), `type-title` (section heading), `type-subhead` (card title / sub-section). Running text may use `type-body`.
- **Do not** set `font-*` weight, `tracking-*` or `leading-*` by hand on headings; the token owns them.
- **Page titles** use one of two components, never a hand-rolled `<h1>`: `page_masthead` for public pages (centered, bordered; `size={:default}` for section hubs, `size={:compact}` for content/legal/form pages; eyebrow says what kind of page, title says what is on it, intro goes in `subtitle`) and `page_header` for signed-in app pages (left-aligned, with an `actions` slot). The cabin pages (Tahoe, Clear Lake) keep their own photo hero. One `<h1>` per page.
- Uppercase is reserved for the eyebrow tier: use `type-eyebrow` at `text-xs`/`text-sm` for labels, badges and table-column captions. **Never** add a bare `uppercase` class, and never uppercase headings, body text or anything at `text-base` or larger (signage in `event_tv_poster.ex` is the only exception).
- No `font-black` or `font-extrabold` outside signage; use the tokens or `font-bold`.
- No `transition-all`; use `transition`, `transition-colors`, or an explicit `transition-[...]`.

### Admin tables

Every admin table follows one column order and one vocabulary, so people can scan any list the same way.

- **Order:** identity (Title / Name / Reference) → the person or entity it belongs to (User, Property, Event) → details (amounts, dates that describe the thing, counts) → **Status** → **Created by** → **Created** → actions. Secondary status columns (e.g. "QuickBooks Sync", "Checked In") sit right after Status.
- **Terms:** `Status` (never State / Account Status), `Created by` (never Author / Creator / Submitted By / Issued by), `Created` (never Booked / Submitted / Order Date / Reported), `User` for the account a row belongs to (never Guest / Member). Keep a specific verb only when it is a different event than creation (Sent, Applied, Paid, Expires, Received, Processed). Don't add "At" or "Date" suffixes to column names.
- Chronological logs and ledgers (ledger entries, scan results, email/notification logs, expense line items) stay date-first.
- Filter labels and mobile cards use the same terms as the table.

### Phoenix guidelines

- Out of the box, `core_components.ex` imports an `<.icon name="hero-x-mark" class="w-5 h-5"/>` component for for hero icons. **Always** use the `<.icon>` component for icons, **never** use `Heroicons` modules or similar
- **Always** use the imported `<.input>` component for form inputs from `core_components.ex` when available. `<.input>` is imported and using it will will save steps and prevent errors
- If you override the default input classes (`<.input class="myclass px-2 py-1 rounded-lg">)`) class with your own values, no default classes are inherited, so your
  custom classes must fully style the input
- When dealing with money we store money in the database as Dollars and use the `ex_money_sql` library where the types for migrations is: `:money_with_currency` and the type in the model code: `Money.Ecto.Composite.Type`. For example `Money.new(:USD, 100)` which will create a USD object for `$100.00`.

<!-- usage-rules-start -->
<!-- phoenix:elixir-start -->

## Elixir guidelines

### Gradual typing (Elixir 1.20+)

The project targets **Elixir 1.20**, which infers types at compile time and reports **verified bugs** (disjoint types) and dead code as compiler warnings—no `@spec` or type annotations required yet.

- CI and `mix precommit` use `mix compile --warnings-as-errors`, so typing violations fail the build. Treat new compile warnings as real defects: narrow with `case`/guards before use, remove unreachable clauses, and avoid redundant `nil` checks when types are already narrowed.
- [Gradual set-theoretic types](https://hexdocs.pm/elixir/gradual-set-theoretic-types.html) and the [type cheatsheet](https://hexdocs.pm/elixir/typespecs.html#set-theoretic-types) explain the model.
- **Dialyzer** (`mix dialyzer` in precommit) remains complementary; do not remove `@dialyzer` suppressions in the same change as typing fixes unless you confirm Dialyzer is clean without them.
- Faster compiles: `mix.exs` sets `elixirc_options: [module_definition: :interpreted]` in dev/prod (~15% faster clean compile here; safe for production `.beam` output). Test env omits it to avoid gradual-typing noise on intentional invalid-arg tests.

- Elixir lists **do not support index based access via the access syntax**

  **Never do this (invalid)**:

      i = 0
      mylist = ["blue", "green"]
      mylist[i]

  Instead, **always** use `Enum.at`, pattern matching, or `List` for index based list access, ie:

      i = 0
      mylist = ["blue", "green"]
      Enum.at(mylist, i)

- Elixir variables are immutable, but can be rebound, so for block expressions like `if`, `case`, `cond`, etc
  you _must_ bind the result of the expression to a variable if you want to use it and you CANNOT rebind the result inside the expression, ie:

      # INVALID: we are rebinding inside the `if` and the result never gets assigned
      if connected?(socket) do
        socket = assign(socket, :val, val)
      end

      # VALID: we rebind the result of the `if` to a new variable
      socket =
        if connected?(socket) do
          assign(socket, :val, val)
        end

- **Never** nest multiple modules in the same file as it can cause cyclic dependencies and compilation errors
- **Never** inline CSS. Always use `app.css` if you need to add CSS. Use Tailwind classes as much as possible.
- **Never** use map access syntax (`changeset[:field]`) on structs as they do not implement the Access behaviour by default. For regular structs, you **must** access the fields directly, such as `my_struct.field` or use higher level APIs that are available on the struct if they exist, `Ecto.Changeset.get_field/2` for changesets
- Elixir's standard library has everything necessary for date and time manipulation. Familiarize yourself with the common `Time`, `Date`, `DateTime`, and `Calendar` interfaces by accessing their documentation as necessary. **Never** install additional dependencies unless asked or for date/time parsing (which you can use the `date_time_parser` package)
- Don't use `String.to_atom/1` on user input (memory leak risk)
- Predicate function names should not start with `is_` and should end in a question mark. Names like `is_thing` should be reserved for guards
- Elixir's builtin OTP primitives like `DynamicSupervisor` and `Registry`, require names in the child spec, such as `{DynamicSupervisor, name: MyApp.MyDynamicSup}`, then you can use `DynamicSupervisor.start_child(MyApp.MyDynamicSup, child_spec)`
- Use `Task.async_stream(collection, callback, options)` for concurrent enumeration with back-pressure. The majority of times you will want to pass `timeout: :infinity` as option

## Mix guidelines

- Read the docs and options before using tasks (by using `mix help task_name`)
- To debug test failures, run tests in a specific file with `mix test test/my_test.exs` or run all previously failed tests with `mix test --failed`
- `mix deps.clean --all` is **almost never needed**. **Avoid** using it unless you have good reason

## Logging guidelines

- **Always** use the custom `Ysc.Logging` module instead of Elixir's standard `Logger` module
- **Never** use `Logger.error`, `Logger.warning`, `Logger.info`, or `Logger.debug` directly. Instead use `Ysc.Logging.error`, `Ysc.Logging.warning`, `Ysc.Logging.info`, and `Ysc.Logging.debug`
- The `Ysc.Logging` module provides automatic Sentry error reporting for error-level logs and is silent during tests
- You **must** add `require Ysc.Logging` at the module level before using any `Ysc.Logging` functions
- For error logging with Sentry integration, use `Ysc.Logging.error/2` with options like `:error`, `:stacktrace`, `:extra`, and `:tags`

  Example:

      defmodule MyModule do
        require Ysc.Logging

        def my_function do
          Ysc.Logging.error("Something went wrong",
            error: exception,
            stacktrace: __STACKTRACE__,
            extra: %{user_id: user.id}
          )
        end
      end

  <!-- phoenix:elixir-end -->
  <!-- phoenix:phoenix-start -->

## Phoenix guidelines

- Remember Phoenix router `scope` blocks include an optional alias which is prefixed for all routes within the scope. **Always** be mindful of this when creating routes within a scope to avoid duplicate module prefixes.

- You **never** need to create your own `alias` for route definitions! The `scope` provides the alias, ie:

      scope "/admin", AppWeb.Admin do
        pipe_through :browser

        live "/users", UserLive, :index
      end

  the UserLive route would point to the `AppWeb.Admin.UserLive` module

- `Phoenix.View` no longer is needed or included with Phoenix, don't use it
  <!-- phoenix:phoenix-end -->
  <!-- phoenix:ecto-start -->

## Ecto Guidelines

- **Always** preload Ecto associations in queries when they'll be accessed in templates, ie a message that needs to reference the `message.user.email`
- Remember `import Ecto.Query` and other supporting modules when you write `seeds.exs`
- `Ecto.Schema` fields always use the `:string` type, even for `:text`, columns, ie: `field :name, :string`
- `Ecto.Changeset.validate_number/2` **DOES NOT SUPPORT the `:allow_nil` option**. By default, Ecto validations only run if a change for the given field exists and the change value is not nil, so such as option is never needed
- You **must** use `Ecto.Changeset.get_field(changeset, :field)` to access changeset fields
- Fields which are set programatically, such as `user_id`, must not be listed in `cast` calls or similar for security purposes. Instead they must be explicitly set when creating the struct
  <!-- phoenix:ecto-end -->
  <!-- phoenix:html-start -->

## Phoenix HTML guidelines

- Phoenix templates **always** use `~H` or .html.heex files (known as HEEx), **never** use `~E`
- **Always** use the imported `Phoenix.Component.form/1` and `Phoenix.Component.inputs_for/1` function to build forms. **Never** use `Phoenix.HTML.form_for` or `Phoenix.HTML.inputs_for` as they are outdated
- When building forms **always** use the already imported `Phoenix.Component.to_form/2` (`assign(socket, form: to_form(...))` and `<.form for={@form} id="msg-form">`), then access those forms in the template via `@form[:field]`
- **Always** add unique DOM IDs to key elements (like forms, buttons, etc) when writing templates, these IDs can later be used in tests (`<.form for={@form} id="product-form">`)
- For "app wide" template imports, you can import/alias into the `my_app_web.ex`'s `html_helpers` block, so they will be available to all LiveViews, LiveComponent's, and all modules that do `use MyAppWeb, :html` (replace "my_app" by the actual app name)

- Elixir supports `if/else` but **does NOT support `if/else if` or `if/elsif`. **Never use `else if` or `elseif` in Elixir**, **always\*\* use `cond` or `case` for multiple conditionals.

  **Never do this (invalid)**:

      <%= if condition do %>
        ...
      <% else if other_condition %>
        ...
      <% end %>

  Instead **always** do this:

      <%= cond do %>
        <% condition -> %>
          ...
        <% condition2 -> %>
          ...
        <% true -> %>
          ...
      <% end %>

- HEEx require special tag annotation if you want to insert literal curly's like `{` or `}`. If you want to show a textual code snippet on the page in a `<pre>` or `<code>` block you _must_ annotate the parent tag with `phx-no-curly-interpolation`:

      <code phx-no-curly-interpolation>
        let obj = {key: "val"}
      </code>

  Within `phx-no-curly-interpolation` annotated tags, you can use `{` and `}` without escaping them, and dynamic Elixir expressions can still be used with `<%= ... %>` syntax

- HEEx class attrs support lists, but you must **always** use list `[...]` syntax. You can use the class list syntax to conditionally add classes, **always do this for multiple class values**:

      <a class={[
        "px-2 text-white",
        @some_flag && "py-5",
        if(@other_condition, do: "border-red-500", else: "border-blue-100"),
        ...
      ]}>Text</a>

  and **always** wrap `if`'s inside `{...}` expressions with parens, like done above (`if(@other_condition, do: "...", else: "...")`)

  and **never** do this, since it's invalid (note the missing `[` and `]`):

      <a class={
        "px-2 text-white",
        @some_flag && "py-5"
      }> ...
      => Raises compile syntax error on invalid HEEx attr syntax

- **Never** use `<% Enum.each %>` or non-for comprehensions for generating template content, instead **always** use `<%= for item <- @collection do %>`
- HEEx HTML comments use `<%!-- comment --%>`. **Always** use the HEEx HTML comment syntax for template comments (`<%!-- comment --%>`)
- HEEx allows interpolation via `{...}` and `<%= ... %>`, but the `<%= %>` **only** works within tag bodies. **Always** use the `{...}` syntax for interpolation within tag attributes, and for interpolation of values within tag bodies. **Always** interpolate block constructs (if, cond, case, for) within tag bodies using `<%= ... %>`.

  **Always** do this:

        <div id={@id}>
          {@my_assign}
          <%= if @some_block_condition do %>
            {@another_assign}
          <% end %>
        </div>

  and **Never** do this – the program will terminate with a syntax error:

        <%!-- THIS IS INVALID NEVER EVER DO THIS --%>
        <div id="<%= @invalid_interpolation %>">
          {if @invalid_block_construct do}
          {end}
        </div>

  <!-- phoenix:html-end -->
  <!-- phoenix:liveview-start -->

## Phoenix LiveView guidelines

- **Never** use the deprecated `live_redirect` and `live_patch` functions, instead **always** use the `<.link navigate={href}>` and `<.link patch={href}>` in templates, and `push_navigate` and `push_patch` functions LiveViews
- **Avoid LiveComponent's** unless you have a strong, specific need for them
- LiveViews should be named like `AppWeb.WeatherLive`, with a `Live` suffix. When you go to add LiveView routes to the router, the default `:browser` scope is **already aliased** with the `AppWeb` module, so you can just do `live "/weather", WeatherLive`
- Remember anytime you use `phx-hook="MyHook"` and that js hook manages its own DOM, you **must** also set the `phx-update="ignore"` attribute
- **Never** write embedded `<script>` tags in HEEx. Instead always write your scripts and hooks in the `assets/js` directory and integrate them with the `assets/js/app.js` file

### Phoenix LiveView Performance

Always ensure you optimize for optimal performance. Below guidelines will help.

- Memory Management
  - Use `temporary_assigns` for data that only needs to be rendered once (e.g., search results, flash messages) to clear it from server RAM immediately after the diff is sent.
  - Store minimal data in `socket.assigns`; pick specific fields (e.g., `user.id`) rather than full, deeply-nested Ecto structs to reduce the memory footprint per process.
  - Configure `:hibernate_after` in the socket to compress the state of idle processes.

- List Rendering & Diffing
  - Implement LiveView Streams (`stream/4`) for large lists to send only the changes (insertions/deletions) rather than re-diffing the entire collection.
  - Wrap list items in `LiveComponent` to isolate updates; this ensures a change in one item doesn't trigger a re-render of the entire list.

- Client-Side Efficiency
  - Use `phx-debounce` and `phx-throttle` on inputs and buttons to limit the frequency of messages sent over the WebSocket.
  - Leverage `Phoenix.LiveView.JS` for purely visual logic (toggling menus, adding CSS classes) to execute changes instantly without a server round-trip.
  - Wrap heavy data loading in if `connected?(socket)` to ensure the initial static HTML response is delivered as fast as possible.

- Async & Non-Blocking Ops
  - Use `assign_async` or `start_async` to fetch data in the background, preventing slow DB queries or API calls from freezing the UI.
  - Delegate heavy computations (PDF generation, data exports) to background workers like Oban and update the UI via PubSub.

- Database Best Practices
  - Apply Projection Queries (`Ecto.Query.select`) to retrieve only the columns necessary for rendering.
  - Prevent N+1 queries by preloading all required associations in `mount/3` or `handle_params/3`.

### LiveView streams

- **Always** use LiveView streams for collections for assigning regular lists to avoid memory ballooning and runtime termination with the following operations:
  - basic append of N items - `stream(socket, :messages, [new_msg])`
  - resetting stream with new items - `stream(socket, :messages, [new_msg], reset: true)` (e.g. for filtering items)
  - prepend to stream - `stream(socket, :messages, [new_msg], at: -1)`
  - deleting items - `stream_delete(socket, :messages, msg)`

- When using the `stream/3` interfaces in the LiveView, the LiveView template must 1) always set `phx-update="stream"` on the parent element, with a DOM id on the parent element like `id="messages"` and 2) consume the `@streams.stream_name` collection and use the id as the DOM id for each child. For a call like `stream(socket, :messages, [new_msg])` in the LiveView, the template would be:

      <div id="messages" phx-update="stream">
        <div :for={{id, msg} <- @streams.messages} id={id}>
          {msg.text}
        </div>
      </div>

- LiveView streams are _not_ enumerable, so you cannot use `Enum.filter/2` or `Enum.reject/2` on them. Instead, if you want to filter, prune, or refresh a list of items on the UI, you **must refetch the data and re-stream the entire stream collection, passing reset: true**:

      def handle_event("filter", %{"filter" => filter}, socket) do
        # re-fetch the messages based on the filter
        messages = list_messages(filter)

        {:noreply,
        socket
        |> assign(:messages_empty?, messages == [])
        # reset the stream with the new messages
        |> stream(:messages, messages, reset: true)}
      end

- LiveView streams _do not support counting or empty states_. If you need to display a count, you must track it using a separate assign. For empty states, you can use Tailwind classes:

      <div id="tasks" phx-update="stream">
        <div class="hidden only:block">No tasks yet</div>
        <div :for={{id, task} <- @stream.tasks} id={id}>
          {task.name}
        </div>
      </div>

  The above only works if the empty state is the only HTML block alongside the stream for-comprehension.

- **Never** use the deprecated `phx-update="append"` or `phx-update="prepend"` for collections

### LiveView tests

- `Phoenix.LiveViewTest` module and `LazyHTML` (included) for making your assertions
- Form tests are driven by `Phoenix.LiveViewTest`'s `render_submit/2` and `render_change/2` functions
- Come up with a step-by-step test plan that splits major test cases into small, isolated files. You may start with simpler tests that verify content exists, gradually add interaction tests
- **Always reference the key element IDs you added in the LiveView templates in your tests** for `Phoenix.LiveViewTest` functions like `element/2`, `has_element/2`, selectors, etc
- **Never** tests again raw HTML, **always** use `element/2`, `has_element/2`, and similar: `assert has_element?(view, "#my-form")`
- Instead of relying on testing text content, which can change, favor testing for the presence of key elements
- Focus on testing outcomes rather than implementation details
- Be aware that `Phoenix.Component` functions like `<.form>` might produce different HTML than expected. Test against the output HTML structure, not your mental model of what you expect it to be
- When facing test failures with element selectors, add debug statements to print the actual HTML, but use `LazyHTML` selectors to limit the output, ie:

      html = render(view)
      document = LazyHTML.from_fragment(html)
      matches = LazyHTML.filter(document, "your-complex-selector")
      IO.inspect(matches, label: "Matches")

### Form handling

#### Creating a form from params

If you want to create a form based on `handle_event` params:

    def handle_event("submitted", params, socket) do
      {:noreply, assign(socket, form: to_form(params))}
    end

When you pass a map to `to_form/1`, it assumes said map contains the form params, which are expected to have string keys.

You can also specify a name to nest the params:

    def handle_event("submitted", %{"user" => user_params}, socket) do
      {:noreply, assign(socket, form: to_form(user_params, as: :user))}
    end

#### Creating a form from changesets

When using changesets, the underlying data, form params, and errors are retrieved from it. The `:as` option is automatically computed too. E.g. if you have a user schema:

    defmodule MyApp.Users.User do
      use Ecto.Schema
      ...
    end

And then you create a changeset that you pass to `to_form`:

    %MyApp.Users.User{}
    |> Ecto.Changeset.change()
    |> to_form()

Once the form is submitted, the params will be available under `%{"user" => user_params}`.

In the template, the form form assign can be passed to the `<.form>` function component:

    <.form for={@form} id="todo-form" phx-change="validate" phx-submit="save">
      <.input field={@form[:field]} type="text" />
    </.form>

Always give the form an explicit, unique DOM ID, like `id="todo-form"`.

#### Avoiding form errors

**Always** use a form assigned via `to_form/2` in the LiveView, and the `<.input>` component in the template. In the template **always access forms this**:

    <%!-- ALWAYS do this (valid) --%>
    <.form for={@form} id="my-form">
      <.input field={@form[:field]} type="text" />
    </.form>

And **never** do this:

    <%!-- NEVER do this (invalid) --%>
    <.form for={@changeset} id="my-form">
      <.input field={@changeset[:field]} type="text" />
    </.form>

- You are FORBIDDEN from accessing the changeset in the template as it will cause errors
- **Never** use `<.form let={f} ...>` in the template, instead **always use `<.form for={@form} ...>`**, then drive all form references from the form assign as in `@form[:field]`. The UI should **always** be driven by a `to_form/2` assigned in the LiveView module that is derived from a changeset

  <!-- phoenix:liveview-end -->
  <!-- usage-rules-end -->

## Query EXPLAIN (CI)

All `lib/ysc` modules with Ecto queries should expose `ci_query_explain_query/0` returning `%Ecto.Query{}` (no `Repo` calls). Use `Ysc.Ci.QueryExplain.Fixtures` for stable IDs. Any PR that touches `lib/ysc/**/*.ex` runs **all** `Ysc.*` explain targets in CI.

Verify: `make query-explain-staged` or `mix ci.query_explain.suggest`. Full guide: [docs/QUERY_EXPLAIN_CI.md](docs/QUERY_EXPLAIN_CI.md).

## Shell Scripts

- Always use `#!/usr/bin/env bash` as shebang for scripts

## Cursor Cloud specific instructions

### System dependencies (pre-installed in environment)

- **Erlang/OTP 27–28** (see `.tool-versions`; CI uses the same `.tool-versions` as local dev)
- **Elixir 1.20.2** (see `.tool-versions`; use `asdf install` or the [official release](https://github.com/elixir-lang/elixir/releases/tag/v1.20.2))
- **Hex 2.5.1-dev** (via `etc/scripts/install_hex.sh`; needed for `mix hex.audit` advisory ignores until Hex 2.5.1 ships on hex.pm)
- **Docker** with `docker compose` (fuse-overlayfs storage driver, iptables-legacy)
- **shellcheck** and **shfmt** (for shell script linting)
- **inotify-tools** (for Phoenix live reload file watching)

### Starting services

1. **Docker daemon**: `sudo dockerd &>/tmp/dockerd.log &` (wait ~3s for startup)
2. **PostgreSQL + MinIO**: `sudo docker compose -f etc/docker/docker-compose.yml up -d`
3. **Dev server**: `set -a && source .env && set +a && mix phx.server` (runs on port 4000)

### Key caveats

- The `.env` file must exist with at least `STRIPE_SECRET`, `STRIPE_PUBLIC_KEY`, and `STRIPE_WEBHOOK_SECRET` keys (placeholder values work for basic dev/test but Stripe-dependent features won't function)
- The `make dev` target calls `etc/scripts/check_dev_prerequisites.sh` which uses `tput` for coloring; if this fails in a non-TTY context, run `mix phx.server` directly with `.env` sourced
- Test suite runs with `MIX_ENV=test mix test` (7256 tests); no external services needed beyond PostgreSQL
- Docker containers must be started with `sudo docker compose` since the daemon runs as root in this environment
- `.tool-versions` specifies `elixir 1.20.2-otp-28` and `erlang 28.3`; production Docker uses Elixir 1.20.2 on OTP 27.3
- Custom Credo checks live in `dev/ysc/credo/` and are compiled via `elixirc_paths` in dev/test
- Lint: `mix format --check-formatted && mix credo --all` plus `shellcheck` and `shfmt -d -i 2 -ci` on shell scripts (see Makefile `lint` target)
- The seeded admin account is `admin@ysc.org` / `very_secure_password`
- After login, the app may redirect to an onboarding page; navigate to `/admin` directly to access the admin dashboard
