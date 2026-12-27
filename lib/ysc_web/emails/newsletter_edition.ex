defmodule YscWeb.Emails.NewsletterEdition do
  @moduledoc """
  Email template for newsletter editions (curated: cover, intro, posts, events).
  """
  alias Ysc.Events
  alias Ysc.Events.Event
  alias Ysc.Media.Image
  alias HtmlSanitizeEx
  alias YscWeb.Emails.EventHelpers

  use MjmlEEx,
    mjml_template: "templates/newsletter_edition.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  import YscWeb.Emails.Helpers,
    only: [
      absolute_url: 1,
      attendee_greeting_name: 1,
      event_cover_image_url: 1,
      event_url: 1
    ]

  @doc """
  Transforms Trix editor HTML into email-safe HTML for use inside MJML mj-text blocks.

  Trix produces HTML with `<figure>` wrappers, `data-trix-*` attributes, and class names
  that reference Trix's own CSS — none of which renders correctly in email clients.

  Transformations applied:
    - Trix figure attachments (`<figure><a><img><figcaption>`) → `<img>` with inline styles
      plus an optional styled caption `<p>`.
    - All `data-trix-*` attributes stripped.
    - All `class` and author `style` attributes stripped (Trix CSS is not present
      in email clients; Finding 109: leftover `style` painted over the public
      archive iframe). Headings and images still receive the styles this module
      adds itself.
    - Headings (`h1`–`h6`) given explicit inline styles. Email clients fall back to their
      own defaults (an unstyled `<h1>` is 32px, larger than the edition title), so intro
      headings are pinned to a size below the edition title.
    - Standard formatting tags (`em`, `strong`, `a`, `br`, `ul`, `ol`, `li`, etc.) kept as-is.
  """
  def email_safe_html(nil), do: ""
  def email_safe_html(""), do: ""

  def email_safe_html(html) when is_binary(html) do
    case String.trim(html) do
      "" ->
        ""

      trimmed ->
        trimmed
        |> Floki.parse_fragment!()
        |> transform_nodes_for_email()
        |> Floki.raw_html()
    end
  end

  @dropped_email_tags ~w(
    script style iframe object embed form svg link meta base
    video audio applet
  )

  @heading_font "Ubuntu,Helvetica,Arial,sans-serif"

  # Intro headings sit below the edition title (28px) and the "Club Updates" /
  # "Upcoming events" section headers (22px) in the visual hierarchy.
  @heading_sizes %{
    "h1" => "20px",
    "h2" => "20px",
    "h3" => "17px",
    "h4" => "17px",
    "h5" => "17px",
    "h6" => "17px"
  }

  defp transform_nodes_for_email(nodes) do
    Enum.flat_map(nodes, &transform_node_for_email/1)
  end

  # Convert Trix figure attachments to email-safe HTML.
  #
  # Image attachments → <img> + optional styled caption <p>.
  # Non-image file attachments → styled download link <a> inside a <p>.
  defp transform_node_for_email({"figure", _attrs, children}) do
    fragment = [{"figure", [], children}]

    case Floki.find(fragment, "img") do
      [{"img", img_attrs, _} | _] ->
        src = floki_attr(img_attrs, "src")
        alt = floki_attr(img_attrs, "alt") || ""

        img_nodes =
          if src do
            [
              {"img",
               [
                 {"src", src},
                 {"alt", alt},
                 {"style",
                  "max-width:100%;height:auto;display:block;margin:8px auto;border-radius:4px;"}
               ], []}
            ]
          else
            []
          end

        caption_nodes =
          case Floki.find(fragment, "figcaption") do
            [cap | _] ->
              text = cap |> Floki.text() |> String.trim()

              if text != "" do
                [
                  {"p",
                   [
                     {"style",
                      "text-align:center;font-size:12px;color:#666666;font-style:italic;margin:4px 0 12px 0;"}
                   ], [text]}
                ]
              else
                []
              end

            _ ->
              []
          end

        img_nodes ++ caption_nodes

      _ ->
        # Non-image file attachment — render as a download link button
        href =
          case Floki.find(fragment, "a") do
            [{"a", a_attrs, _} | _] -> floki_attr(a_attrs, "href")
            _ -> nil
          end

        filename =
          case Floki.find(fragment, ".attachment__name") do
            [node | _] -> node |> Floki.text() |> String.trim()
            _ -> nil
          end

        filesize =
          case Floki.find(fragment, ".attachment__size") do
            [node | _] -> node |> Floki.text() |> String.trim()
            _ -> nil
          end

        label =
          case {filename, filesize} do
            {nil, _} -> "Download file"
            {name, nil} -> name
            {name, size} -> "#{name} (#{size})"
          end

        if href do
          [
            {"p", [{"style", "margin:8px 0 16px 0;"}],
             [
               {"a",
                [
                  {"href", href},
                  {"style",
                   "display:inline-block;padding:8px 14px;background-color:#f5f5f5;border:1px solid #dddddd;border-radius:4px;text-decoration:none;color:#333333;font-size:14px;font-family:Arial,Helvetica,sans-serif;"}
                ], [label]}
             ]}
          ]
        else
          if filename, do: [{"p", [], [label]}], else: []
        end
    end
  end

  # Trix serializes every paragraph as a <div>. Convert these to <p> elements
  # so that email clients render paragraph spacing correctly. <br>-only blocks
  # (Trix's empty-line representation) are dropped to avoid spurious blank lines.
  defp transform_node_for_email({"div", _attrs, children}) do
    inner = transform_nodes_for_email(children)

    case inner do
      # <div><br></div> — Trix empty-block placeholder; emit a spacing <br>
      [{"br", _, _}] -> [{"br", [], []}]
      # All other div blocks → <p>
      _ -> [{"p", [], inner}]
    end
  end

  # Headings: drop author attributes and apply fixed, email-safe inline styles.
  defp transform_node_for_email({tag, _attrs, children})
       when tag in ["h1", "h2", "h3", "h4", "h5", "h6"] do
    style =
      "margin:24px 0 8px 0;font-family:#{@heading_font};" <>
        "font-size:#{Map.fetch!(@heading_sizes, tag)};font-weight:bold;" <>
        "line-height:1.3;color:#000000;"

    [{tag, [{"style", style}], transform_nodes_for_email(children)}]
  end

  # Strip dangerous tags entirely. Remaining tags keep safe attrs only.
  defp transform_node_for_email({tag, _attrs, _children})
       when tag in @dropped_email_tags do
    []
  end

  defp transform_node_for_email({tag, attrs, children}) do
    safe_attrs =
      Enum.reject(attrs, fn {name, value} ->
        String.starts_with?(name, "data-trix") or name in ["class", "style"] or
          String.starts_with?(name, "on") or
          (is_binary(value) and
             String.match?(
               String.trim(value) |> String.downcase(),
               ~r/^(javascript|data|vbscript):/
             ))
      end)

    [{tag, safe_attrs, transform_nodes_for_email(children)}]
  end

  defp transform_node_for_email(text) when is_binary(text), do: [text]

  defp floki_attr(attrs, name) do
    case Enum.find(attrs, fn {k, _} -> k == name end) do
      {_, v} -> v
      nil -> nil
    end
  end

  def get_template_name do
    "newsletter_edition"
  end

  def present_unsubscribe_url?(url)
  def present_unsubscribe_url?(nil), do: false
  def present_unsubscribe_url?(""), do: false
  def present_unsubscribe_url?("#"), do: false
  def present_unsubscribe_url?(_url), do: true

  defp build_unsubscribe_url(token, _edition_id)
       when not is_binary(token) or token == "",
       do: "#"

  defp build_unsubscribe_url(token, edition_id) when is_binary(edition_id) do
    absolute_url(
      "/newsletter/unsubscribe/" <> token <> "?edition_id=" <> edition_id
    )
  end

  defp build_unsubscribe_url(token, _edition_id) do
    absolute_url("/newsletter/unsubscribe/" <> token)
  end

  @doc """
  Edition, post, and event fields shared by every recipient of a newsletter blast.

  Compute this once per send, then `personalize/3` per subscriber so we do not
  re-run `selling_fast` queries, HTML sanitization, or event mapping for every
  email. Matches `EventNotification.prepare_shared_email_data/1`.
  """
  # intro_html and notices_html are produced by email_safe_html/1 which strips all
  # attributes and unknown tags via Floki; content is admin-authored only.
  # sobelow_skip ["XSS.Raw"]
  def build_shared_assigns(edition, posts, events) do
    intro_html = email_safe_html(edition.intro_text)
    notices_html = email_safe_html(Map.get(edition, :notices_text))

    %{
      edition_title: edition.title,
      edition_date: edition_date_label(Map.get(edition, :sent_at)),
      intro_text: Phoenix.HTML.raw(intro_html),
      intro_text?: intro_html != "",
      cover_image_url: cover_image_url(edition),
      posts: Enum.map(posts, &(&1 |> post_render_map() |> tag_link(edition))),
      events: events |> event_render_maps() |> Enum.map(&tag_link(&1, edition)),
      notices_text: Phoenix.HTML.raw(notices_html),
      notices_text?: notices_html != ""
    }
  end

  # Email apps send no referrer, so links in a sent edition carry their source
  # and the edition for `Ysc.Analytics`. The archive and editor preview stay
  # untagged.
  defp tag_link(%{url: url} = item, edition) do
    query =
      [
        utm_source: "newsletter",
        utm_medium: "email",
        utm_campaign: Map.get(edition, :id)
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> URI.encode_query()

    %{item | url: url <> "?" <> query}
  end

  @doc """
  Adds the subscriber-specific greeting and unsubscribe URL to shared assigns.
  """
  def personalize(shared, subscriber, edition_id \\ nil) do
    Map.merge(shared, %{
      first_name: attendee_greeting_name(subscriber),
      unsubscribe_url:
        build_unsubscribe_url(subscriber.subscription_token, edition_id)
    })
  end

  @doc """
  Builds the assign map for the newsletter edition template.

  Use with `NewsletterEdition.render(NewsletterEdition.build_assigns(edition, subscriber, posts, events))`.
  """
  def build_assigns(edition, subscriber, posts, events) do
    edition
    |> build_shared_assigns(posts, events)
    |> personalize(subscriber, Map.get(edition, :id))
  end

  @doc """
  Builds assigns for archiving a sent edition (no subscriber context).

  Produces the same output as `build_preview_assigns/5` but accepts the full
  edition struct (with `:cover_image` preloaded) so callers don't need to
  extract the cover URL themselves.
  """
  def build_archive_assigns(edition, posts, events) do
    build_preview_assigns(
      edition.title,
      edition.intro_text,
      cover_image_url(edition),
      posts,
      events,
      Map.get(edition, :sent_at),
      Map.get(edition, :notices_text)
    )
  end

  @doc """
  Builds assigns for the admin editor preview (full email as recipients see it).

  Uses a placeholder subscriber so first_name is "there" and unsubscribe_url points
  to the public unsubscribe page (recipients get their own link in the real email).
  """
  # intro_html and notices_html are produced by email_safe_html/1 which strips all
  # attributes and unknown tags via Floki; content is admin-authored only.
  # sobelow_skip ["XSS.Raw"]
  def build_preview_assigns(
        title,
        intro_text,
        cover_image_url,
        posts,
        events,
        sent_at \\ nil,
        notices_text \\ nil
      ) do
    intro_html = email_safe_html(intro_text)
    notices_html = email_safe_html(notices_text)

    %{
      first_name: "there",
      edition_title: title,
      edition_date: edition_date_label(sent_at),
      intro_text: Phoenix.HTML.raw(intro_html),
      intro_text?: intro_html != "",
      cover_image_url: cover_image_url,
      posts: Enum.map(posts, &post_render_map/1),
      events: event_render_maps(events),
      notices_text: Phoenix.HTML.raw(notices_html),
      notices_text?: notices_html != "",
      unsubscribe_url: "/newsletter/unsubscribe/preview"
    }
  end

  defp cover_image_url(%{cover_image: nil}), do: nil
  defp cover_image_url(%{cover_image: img}), do: Image.display_path(img)

  defp edition_date_label(nil) do
    DateTime.utc_now()
    |> DateTime.truncate(:second)
    |> edition_date_label()
  end

  defp edition_date_label(%DateTime{} = dt) do
    "Newsletter, #{Calendar.strftime(dt, "%B %-d, %Y")}"
  end

  defp post_render_map(post) do
    %{
      title: post.title,
      preview_text:
        clean_preview_text(
          post.preview_text || Map.get(post, :rendered_body) ||
            Map.get(post, :raw_body) || ""
        ),
      url: absolute_url("/posts/#{post.url_name}"),
      image_url: post_image_url(post.featured_image)
    }
  end

  defp clean_preview_text(""), do: ""

  defp clean_preview_text(text) do
    text
    |> YscWeb.PlainText.from_html()
    |> String.trim()
    |> then(fn
      "" -> ""
      plain -> String.slice(plain, 0, 200)
    end)
  end

  defp post_image_url(image), do: Image.display_path(image)

  defp event_render_maps([]), do: []

  defp event_render_maps(events) do
    selling_fast_ids =
      events
      |> Enum.reject(&Event.external_ticketing?/1)
      |> Enum.map(& &1.id)
      |> Events.selling_fast_event_ids()

    Enum.map(events, &event_render_map(&1, selling_fast_ids))
  end

  defp event_render_map(event, selling_fast_ids) do
    external_note = EventHelpers.external_ticketing_note(event)
    external? = external_note != nil

    %{
      title: event.title,
      description:
        event.description && HtmlSanitizeEx.strip_tags(event.description),
      short_description: short_description(event.description),
      date_str: format_event_date(event),
      save_the_date: Event.tickets_tbd?(event),
      selling_fast:
        not external? and MapSet.member?(selling_fast_ids, event.id),
      pricing_str: Events.event_pricing_display_string(event),
      # No on-sale date for external events: attendees buy on the organizer's site.
      tickets_on_sale_str:
        if(external?, do: nil, else: format_tickets_on_sale(event)),
      external_note: external_note,
      location_name: event.location_name,
      url: event_url(event.id),
      image_url: event_cover_image_url(event)
    }
  end

  defp short_description(nil), do: nil
  defp short_description(""), do: nil

  defp short_description(desc) when is_binary(desc) do
    desc =
      desc
      |> HtmlSanitizeEx.strip_tags()
      |> String.replace(~r/\s+/, " ")
      |> String.trim()

    if String.length(desc) <= 140,
      do: desc,
      else: String.slice(desc, 0, 137) <> "..."
  end

  defp format_tickets_on_sale(event) do
    case Events.event_earliest_tickets_sale_date(event) do
      nil -> nil
      dt -> "Tickets on sale #{Calendar.strftime(dt, "%b %d, %Y")}"
    end
  end

  defp format_event_date(event) do
    case {event.start_date, event.start_time} do
      {nil, _} ->
        ""

      {date, nil} ->
        Calendar.strftime(date, "%b %d, %Y")

      {date, time} ->
        "#{Calendar.strftime(date, "%b %d")} at #{Calendar.strftime(time, "%H:%M")}"
    end
  end
end
