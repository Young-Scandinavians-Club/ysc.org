defmodule YscWeb.Components.KitchenFund do
  @moduledoc """
  The Tahoe kitchen fundraiser panel: what the money is for, how the club's
  100% match works, a live progress bar of donations and the club match
  against the goal, and the engraved sauna tile thank-you tiers ($200+ and
  $250+).

  The panel's DOM id is a public anchor: newsletters and emails link to
  `/bookings/tahoe#tahoe-kitchen-fund`, and the page's `ScrollToSection` hook
  scrolls there on load. Keep the default `id` stable.
  """
  use Phoenix.Component

  import YscWeb.CoreComponents, only: [icon: 1]

  alias Ysc.MoneyHelper
  alias Ysc.SaunaTiles
  alias Ysc.TahoeKitchenFund

  @doc """
  Fundraiser panel for the Tahoe booking page, shown to members and
  signed-out visitors alike: anyone can donate.

  `progress` is the map from `Ysc.TahoeKitchenFund.progress/0`, or `nil`
  on the dead render so first paint skips the ledger query. The page
  re-assigns it after connect and whenever a donation lands, and the bar
  width eases to the new value.
  """
  attr :id, :string, default: "tahoe-kitchen-fund"
  attr :progress, :map, default: nil

  def kitchen_fund(assigns) do
    assigns =
      assign(assigns,
        donation_url: TahoeKitchenFund.donation_url(),
        goal: TahoeKitchenFund.goal(),
        text_only_minimum: SaunaTiles.text_only_minimum(),
        clip_art_minimum: SaunaTiles.clip_art_minimum()
      )

    ~H"""
    <section
      id={@id}
      aria-labelledby={"#{@id}-heading"}
      class="scroll-mt-28 rounded-lg border border-zinc-200 bg-white overflow-hidden"
    >
      <div class="grid gap-6 p-5 sm:p-6 lg:grid-cols-5 lg:gap-10">
        <div class="lg:col-span-2 space-y-3">
          <div>
            <p class="type-eyebrow text-xs text-blue-700">Tahoe kitchen fund</p>
            <h2
              id={"#{@id}-heading"}
              class="mt-1 text-2xl sm:text-3xl type-title text-zinc-900"
            >
              Help us rebuild the cabin kitchen
            </h2>
          </div>
          <p class="text-sm text-zinc-700 leading-relaxed">
            We're replacing the Tahoe kitchen with a custom, commercial-grade build from a local cabinet maker built to last 30+ years. Anyone can give, and every dollar is matched 100%.
          </p>
          <div class="pt-1 space-y-2">
            <a
              id={"#{@id}-donate"}
              href={@donation_url}
              target="_blank"
              rel="noopener noreferrer"
              class="inline-flex min-h-11 items-center gap-2 rounded-lg bg-blue-600 px-5 py-2.5 text-sm font-semibold text-white transition-colors hover:bg-blue-700"
            >
              <.icon name="hero-heart" class="size-4" /> Donate to the kitchen fund
            </a>
            <p id={"#{@id}-match-note"} class="text-xs text-zinc-500">
              100% match until the {format_dollars(@goal)} combined goal is reached.
            </p>
          </div>
        </div>

        <div class="lg:col-span-3 flex flex-col justify-center gap-4">
          <%= if @progress do %>
            <div class="flex items-end justify-between gap-4">
              <div>
                <p
                  id={"#{@id}-raised"}
                  class="text-3xl sm:text-4xl font-bold text-zinc-900"
                >
                  {format_dollars(@progress.raised)}
                </p>
                <p class="text-sm text-zinc-600">
                  raised of {format_dollars(@goal)} goal
                </p>
              </div>
              <p
                id={"#{@id}-percent"}
                class="text-2xl sm:text-3xl font-semibold text-blue-700"
              >
                {format_percent(@progress.raised_percent)}
              </p>
            </div>

            <div
              id={"#{@id}-bar"}
              role="progressbar"
              aria-label="Tahoe kitchen fund progress"
              aria-valuemin="0"
              aria-valuemax="100"
              aria-valuenow={round(@progress.raised_percent)}
              aria-valuetext={"#{format_dollars(@progress.raised)} of #{format_dollars(@goal)} raised"}
              class="flex h-5 w-full overflow-hidden rounded-full bg-zinc-100 ring-1 ring-inset ring-zinc-200"
            >
              <div
                id={"#{@id}-bar-donated"}
                class="h-full bg-blue-600 transition-[width] duration-700 ease-out"
                style={"width: #{@progress.donated_percent}%"}
              >
              </div>
              <div
                id={"#{@id}-bar-matched"}
                class="h-full bg-teal-500 transition-[width] duration-700 ease-out"
                style={"width: #{@progress.matched_percent}%"}
              >
              </div>
            </div>

            <dl class="grid grid-cols-1 sm:grid-cols-3 gap-px overflow-hidden rounded-lg border border-zinc-200 bg-zinc-200">
              <div class="bg-white px-4 py-3">
                <dt class="flex items-center gap-2 type-eyebrow text-xs text-zinc-500">
                  <span class="size-2.5 rounded-full bg-blue-600" aria-hidden="true"></span>
                  Donations
                </dt>
                <dd
                  id={"#{@id}-donated"}
                  class="mt-1 text-xl font-semibold text-zinc-900"
                >
                  {format_dollars(@progress.donated)}
                </dd>
                <dd class="text-xs text-zinc-500">
                  {donor_label(@progress.donor_count)}
                </dd>
              </div>
              <div class="bg-white px-4 py-3">
                <dt class="flex items-center gap-2 type-eyebrow text-xs text-zinc-500">
                  <span class="size-2.5 rounded-full bg-teal-500" aria-hidden="true"></span>
                  Club match
                </dt>
                <dd
                  id={"#{@id}-matched"}
                  class="mt-1 text-xl font-semibold text-zinc-900"
                >
                  {format_dollars(@progress.matched)}
                </dd>
                <dd class="text-xs text-zinc-500">
                  100% match until the goal is reached
                </dd>
              </div>
              <div class="bg-white px-4 py-3">
                <dt class="flex items-center gap-2 type-eyebrow text-xs text-zinc-500">
                  <span
                    class="size-2.5 rounded-full bg-zinc-200 ring-1 ring-inset ring-zinc-300"
                    aria-hidden="true"
                  ></span>
                  To go
                </dt>
                <dd
                  id={"#{@id}-remaining"}
                  class="mt-1 text-xl font-semibold text-zinc-900"
                >
                  <%= if @progress.goal_reached? do %>
                    Goal reached
                  <% else %>
                    {format_dollars(@progress.remaining)}
                  <% end %>
                </dd>
                <dd class="text-xs text-zinc-500">
                  <%= if @progress.goal_reached? do %>
                    Thank you to everyone who gave
                  <% else %>
                    Donations and match combined
                  <% end %>
                </dd>
              </div>
            </dl>
          <% else %>
            <div id={"#{@id}-loading"} aria-busy="true" aria-live="polite">
              <div class="flex items-end justify-between gap-4">
                <div class="space-y-2">
                  <div class="h-9 w-28 rounded bg-zinc-200 animate-pulse"></div>
                  <p class="text-sm text-zinc-600">
                    raised of {format_dollars(@goal)} goal
                  </p>
                </div>
                <div class="h-8 w-14 rounded bg-zinc-200 animate-pulse"></div>
              </div>
              <div class="mt-4 h-5 w-full overflow-hidden rounded-full bg-zinc-100 ring-1 ring-inset ring-zinc-200">
                <div class="h-full w-1/3 bg-zinc-200 animate-pulse"></div>
              </div>
              <dl class="mt-4 grid grid-cols-1 sm:grid-cols-3 gap-px overflow-hidden rounded-lg border border-zinc-200 bg-zinc-200">
                <div class="bg-white px-4 py-3 space-y-2">
                  <dt class="flex items-center gap-2 type-eyebrow text-xs text-zinc-500">
                    <span
                      class="size-2.5 rounded-full bg-blue-600"
                      aria-hidden="true"
                    ></span>
                    Donations
                  </dt>
                  <dd class="h-6 w-16 rounded bg-zinc-200 animate-pulse"></dd>
                </div>
                <div class="bg-white px-4 py-3 space-y-2">
                  <dt class="flex items-center gap-2 type-eyebrow text-xs text-zinc-500">
                    <span
                      class="size-2.5 rounded-full bg-teal-500"
                      aria-hidden="true"
                    ></span>
                    Club match
                  </dt>
                  <dd class="h-6 w-16 rounded bg-zinc-200 animate-pulse"></dd>
                </div>
                <div class="bg-white px-4 py-3 space-y-2">
                  <dt class="flex items-center gap-2 type-eyebrow text-xs text-zinc-500">
                    <span
                      class="size-2.5 rounded-full bg-zinc-200 ring-1 ring-inset ring-zinc-300"
                      aria-hidden="true"
                    ></span>
                    To go
                  </dt>
                  <dd class="h-6 w-16 rounded bg-zinc-200 animate-pulse"></dd>
                </div>
              </dl>
            </div>
          <% end %>
        </div>
      </div>

      <div
        id={"#{@id}-sauna-tile"}
        class="border-t border-zinc-200 bg-zinc-50/60 px-5 py-4 sm:px-6"
      >
        <div class="grid gap-4 lg:grid-cols-5 lg:items-center lg:gap-10">
          <div class="lg:col-span-2 space-y-1">
            <p class="type-eyebrow text-xs text-blue-700">Thank-you gift</p>
            <h3
              id={"#{@id}-sauna-tile-heading"}
              class="text-base sm:text-lg type-subhead text-zinc-900"
            >
              Your own tile on the sauna wall
            </h3>
            <p class="text-xs sm:text-sm text-zinc-600 leading-relaxed">
              Gifts of {format_dollars(@text_only_minimum)}+ earn a custom engraved tile in the Tahoe sauna—dedicate it to a member, family, or milestone. You'll get an email link right away to preview and submit your design.
            </p>
          </div>

          <div class="lg:col-span-3">
            <dl class="grid grid-cols-1 sm:grid-cols-2 gap-px overflow-hidden rounded-lg border border-zinc-200 bg-zinc-200">
              <div
                id={"#{@id}-tile-tier-text"}
                class="bg-white px-4 py-3"
              >
                <dt class="text-sm font-semibold text-zinc-900">
                  {format_dollars(@text_only_minimum)} and up
                </dt>
                <dd class="mt-0.5 text-xs text-zinc-600 leading-relaxed">
                  Engraved tile with up to three short lines of your text.
                </dd>
              </div>
              <div
                id={"#{@id}-tile-tier-art"}
                class="bg-white px-4 py-3"
              >
                <dt class="text-sm font-semibold text-zinc-900">
                  {format_dollars(@clip_art_minimum)} and up
                </dt>
                <dd class="mt-0.5 text-xs text-zinc-600 leading-relaxed">
                  Three lines of text plus a country outline (Sweden, Norway, Finland, Denmark, Iceland, USA, or all Nordics).
                </dd>
              </div>
            </dl>
          </div>
        </div>
      </div>
    </section>
    """
  end

  defp format_dollars(%Money{} = money) do
    money
    |> MoneyHelper.money_to_cents()
    |> Kernel.div(100)
    |> Integer.to_string()
    |> add_thousands_separators()
    |> then(&"$#{&1}")
  end

  # Whole dollars read better on a headline figure; a $25 donation is never a
  # fraction. Cents only matter in the ledger.
  defp add_thousands_separators(digits) do
    digits
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp format_percent(percent) when percent > 0 and percent < 1, do: "<1%"
  defp format_percent(percent), do: "#{round(percent)}%"

  defp donor_label(0), do: "No donations yet"
  defp donor_label(1), do: "1 donation"
  defp donor_label(count), do: "#{count} donations"
end
