# Sets up an event for trying the waitlist in local development.
#
#     mix run priv/repo/seeds_waitlist.exs
#
# Creates three members (password: very_secure_password) and a new published
# event with three tickets and the waitlist on. Each run adds another event and
# reuses the members.

alias Ysc.Accounts.User
alias Ysc.Events
alias Ysc.Repo

if not Application.get_env(:ysc, :dev_routes, false) do
  raise "This script is only for local development."
end

admin =
  Repo.get_by(User, email: "admin@ysc.org") ||
    raise "No admin@ysc.org user found. Run `mix run priv/repo/seeds.exs` first."

now = DateTime.utc_now() |> DateTime.truncate(:second)

registration_form = %{
  membership_type: "single",
  membership_eligibility: ["citizen_of_scandinavia"],
  occupation: "Plumber",
  birth_date: "1990-01-15",
  address: "Dance St 2",
  country: "US",
  city: "Dance Town",
  region: "CA",
  postal_code: "94700",
  place_of_birth: "SE",
  citizenship: "US",
  most_connected_nordic_country: "SE",
  link_to_scandinavia: "Love it!",
  lived_in_scandinavia: "For a few seconds.",
  spoken_languages: "English and Swedish",
  agreed_to_bylaws: "true",
  agreed_to_bylaws_at: now,
  started: now,
  completed: now,
  browser_timezone: "America/Los_Angeles"
}

members =
  for {first_name, phone_number} <- [
        {"Astrid", "+14155550181"},
        {"Bjorn", "+14155550182"},
        {"Clara", "+14155550183"}
      ] do
    email = "waitlist_#{String.downcase(first_name)}@ysc.org"

    user =
      Repo.get_by(User, email: email) ||
        %User{}
        |> User.registration_changeset(%{
          email: email,
          password: "very_secure_password",
          first_name: first_name,
          last_name: "Waitlist",
          phone_number: phone_number,
          most_connected_country: "SE",
          date_of_birth: ~D[1990-01-15],
          registration_form: registration_form
        })
        |> Repo.insert!()

    user
    |> Ecto.Changeset.change(
      state: :active,
      confirmed_at: now,
      email_verified_at: now,
      password_set_at: now,
      post_migration_onboarding_completed_at: now,
      lifetime_membership_awarded_at: now
    )
    |> Repo.update!()
  end

event_date = DateTime.add(now, 30, :day)

{:ok, event} =
  Events.create_event(%{
    title: "Waitlist test #{Calendar.strftime(now, "%b %d %H:%M")}",
    description: "A small event for trying the waitlist.",
    state: :published,
    published_at: now,
    organizer_id: admin.id,
    start_date: event_date,
    start_time: ~T[18:00:00],
    end_date: event_date,
    end_time: ~T[21:00:00],
    location_name: "Swedish American Hall",
    max_attendees: 3,
    waitlist_enabled: true
  })

for {name, price, quantity} <- [{"Member", 50, 2}, {"Child", 20, 1}] do
  {:ok, _tier} =
    Events.create_ticket_tier(%{
      event_id: event.id,
      name: name,
      type: :paid,
      price: Money.new(price, :USD),
      quantity: quantity
    })
end

IO.puts("""

Waitlist test event: http://localhost:4000/events/#{event.id}
Members (password very_secure_password):
#{Enum.map_join(members, "\n", &"  #{&1.email}")}
""")
