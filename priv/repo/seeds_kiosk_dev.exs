# Local test data for the property kiosk's Rules & info screen: Wi-Fi, an
# active door code and a cabin master (with a phone number) for both cabins.
#
#     mix run priv/repo/seeds_kiosk_dev.exs
#
# Safe to re-run: it only fills in what is missing. Dev only.
#
# Site settings are cached in memory for the life of the server (no TTL), so
# restart `mix phx.server` afterwards for new Wi-Fi values to show up. Door
# codes and cabin masters are read from the database on every request.

import Ecto.Query

alias Ysc.Accounts
alias Ysc.Accounts.User
alias Ysc.Bookings
alias Ysc.Repo
alias Ysc.SiteSettings.SiteSetting

if Mix.env() != :dev do
  raise "seeds_kiosk_dev.exs is for local development only"
end

wifi = %{
  "tahoe" => {"YSC", "Timberland"},
  "clear_lake" => {"YSC-ClearLake", "Kelseyville63"}
}

door_codes = %{tahoe: "4821", clear_lake: "1963"}

cabin_masters = [
  {:tahoe_cabin_master, "+14155550134"},
  {:clear_lake_cabin_master, "+17075550163"}
]

now = DateTime.utc_now() |> DateTime.truncate(:second)

# ── Wi-Fi ─────────────────────────────────────────────────────────────────────

for {property, {network, password}} <- wifi,
    {key, value} <- [{"wifi_network", network}, {"wifi_password", password}] do
  name = "#{property}_#{key}"

  case Repo.get_by(SiteSetting, name: name) do
    nil ->
      Repo.insert!(%SiteSetting{
        name: name,
        value: value,
        group: property,
        inserted_at: now,
        updated_at: now
      })

      IO.puts("Wi-Fi: set #{name} = #{value}")

    %SiteSetting{value: existing} ->
      IO.puts("Wi-Fi: #{name} already set (#{existing})")
  end
end

# ── Door codes ────────────────────────────────────────────────────────────────

for {property, code} <- door_codes do
  case Bookings.get_active_door_code(property) do
    nil ->
      {:ok, _} = Bookings.create_door_code(%{property: property, code: code})
      IO.puts("Door code: #{property} = #{code}")

    active ->
      IO.puts("Door code: #{property} already active (#{active.code})")
  end
end

# ── Cabin masters ─────────────────────────────────────────────────────────────

for {position, phone} <- cabin_masters do
  user =
    Repo.one(from u in User, where: u.board_position == ^position, limit: 1) ||
      Repo.one(
        from u in User,
          where: u.state == :active and is_nil(u.board_position),
          order_by: [asc: u.inserted_at],
          limit: 1
      )

  case user do
    nil ->
      IO.puts(
        "Cabin master: no active user available for #{position}; run seeds.exs first"
      )

    %User{board_position: ^position} = user ->
      user =
        if user.phone_number in [nil, ""] do
          user |> Ecto.Changeset.change(phone_number: phone) |> Repo.update!()
        else
          user
        end

      IO.puts(
        "Cabin master: #{position} is #{user.first_name} #{user.last_name} (#{user.phone_number})"
      )

    user ->
      {:ok, user} = Accounts.assign_board_position(user, position)

      user =
        if user.phone_number in [nil, ""] do
          user |> Ecto.Changeset.change(phone_number: phone) |> Repo.update!()
        else
          user
        end

      IO.puts(
        "Cabin master: assigned #{position} to #{user.first_name} #{user.last_name} (#{user.phone_number})"
      )
  end
end
