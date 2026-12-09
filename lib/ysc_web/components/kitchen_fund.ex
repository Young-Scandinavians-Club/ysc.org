defmodule YscWeb.Components.KitchenFund do
  @moduledoc """
  The Tahoe kitchen fundraiser panel: what the money is for, how the club's
  100% match works, and a live progress bar of donations and the club
  match against the goal.

  The panel's DOM id is a public anchor: newsletters and emails link to
  `/bookings/tahoe#tahoe-kitchen-fund`, and the page's `ScrollToSection` hook
  scrolls there on load. Keep the default `id` stable.
  """
  use Phoenix.Component

  import YscWeb.CoreComponents, only: [icon: 1]

  alias Ysc.MoneyHelper
  alias Ysc.TahoeKitchenFund

  @doc """
  Fundraiser panel for the Tahoe booking page, shown to members and
  signed-out visitors alike: anyone can donate.

  `progress` is the map from `Ysc.TahoeKitchenFund.progress/0`. The page
  re-assigns it whenever a donation lands, and the bar width eases to the new
  value.
  """
  attr :id, :string, default: "tahoe-kitchen-fund"
  attr :progress, :map, required: true

  def kitchen_fund(assigns) do
    assigns = assign(assigns, :donation_url, TahoeKitchenFund.donation_url())

    ~H"""
    <section
      id={@id}
      aria-labelledby={"#{@id}-heading"}
      class="scroll-mt-28 rounded-lg border border-zinc-200 bg-white overflow-hidden"
    >
      <div class="grid gap-8 p-5 sm:p-6 lg:grid-cols-5 lg:gap-10">
        <div class="lg:col-span-2 space-y-4">
          <div>
            <p class="type-eyebrow text-xs text-blue-700">Tahoe kitchen fund</p>
            <h2
              id={"#{@id}-heading"}
              class="mt-1 text-2xl sm:text-3xl type-title text-zinc-900"
            >
              Help us rebuild the cabin kitchen
            </h2>
          </div>
          <p class="text-sm sm:text-base text-zinc-700 leading-relaxed">
            We are replacing the Tahoe kitchen with a custom build from a small, local
            cabinet maker, made to commercial-kitchen standards so it lasts 30 years or more.
          </p>
          <p class="text-sm sm:text-base text-zinc-700 leading-relaxed">
            Anyone can give. The club matches every dollar 100% until the {format_dollars(
              @progress.goal
            )} combined goal is reached, so a $50 gift puts
            $100 toward the kitchen.
          </p>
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
            100% match until the {format_dollars(@progress.goal)} combined goal is reached.
          </p>
        </div>

        <div class="lg:col-span-3 flex flex-col justify-center gap-5">
          <div class="flex items-end justify-between gap-4">
            <div>
              <p
                id={"#{@id}-raised"}
                class="text-3xl sm:text-4xl font-bold text-zinc-900"
              >
                {format_dollars(@progress.raised)}
              </p>
              <p class="text-sm text-zinc-600">
                raised of {format_dollars(@progress.goal)} goal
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
            aria-valuetext={"#{format_dollars(@progress.raised)} of #{format_dollars(@progress.goal)} raised"}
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
