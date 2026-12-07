defmodule Ysc.Bookings.PropertyInfo do
  @moduledoc """
  Property rules and settings shown to guests: the single source for the kiosk's
  `GET /api/v1/mobile/properties/:property/info` response and for the canonical
  waiver document (`Ysc.Bookings.WaiverDocument`), which embeds the same rules.
  """

  alias Ysc.Bookings.PropertyDisplay
  alias Ysc.Bookings.{CabinMaster, SeasonCache, SeasonHelpers}
  alias Ysc.Settings
  alias YscWeb.BookingDisplay

  @doc """
  Property info as the kiosk receives it (string keys), limited to what the
  waiver document needs: `name`, `tabs` and the legacy free-text settings.
  """
  def load(property) when property in [:tahoe, :clear_lake] do
    settings = load_settings(Atom.to_string(property))
    static = static_info(property)

    %{
      "property" => Atom.to_string(property),
      "name" => static.name,
      "tabs" => json_tabs(static.rules_categories, static.rules),
      "check_in_instructions" => Map.get(settings, "check_in_instructions"),
      "check_out_instructions" => Map.get(settings, "check_out_instructions"),
      "notices" => Map.get(settings, "notices")
    }
  end

  @doc "Rules grouped into the tabs the kiosk and the waiver render."
  def tabs(categories, rules) do
    Enum.map(categories, fn %{id: id, title: title} ->
      %{id: id, title: title, sections: Map.get(rules, id, [])}
    end)
  end

  defp json_tabs(categories, rules) do
    categories
    |> tabs(rules)
    |> Enum.map(fn tab ->
      %{
        "id" => tab.id,
        "title" => tab.title,
        "sections" =>
          Enum.map(tab.sections, fn s ->
            %{
              "title" => s[:title] || s["title"],
              "content" => s[:content] || s["content"]
            }
          end)
      }
    end)
  end

  def load_settings(property) do
    prefix = "#{property}_"

    Settings.settings()
    |> Enum.filter(fn setting ->
      String.starts_with?(setting.name, prefix)
    end)
    |> Enum.map(fn setting ->
      key = String.replace_prefix(setting.name, prefix, "")
      {key, setting.value}
    end)
    |> Map.new()
  end

  def static_info(:tahoe) do
    Map.merge(property_hours(), %{
      name: PropertyDisplay.full_name(:tahoe),
      rules_categories: tahoe_rule_categories(),
      rules: tahoe_rules()
    })
  end

  def static_info(:clear_lake) do
    Map.merge(property_hours(), %{
      name: PropertyDisplay.full_name(:clear_lake),
      rules_categories: clear_lake_rule_categories(),
      rules: clear_lake_rules()
    })
  end

  defp property_hours do
    %{
      check_in_time: BookingDisplay.checkin_time_label(),
      check_out_time: BookingDisplay.checkout_time_label()
    }
  end

  # ── Content guidelines ──────────────────────────────────────────────────────
  #
  # This copy is read standing at the kiosk, by people who are already at the
  # cabin, and it is embedded verbatim in the signed waiver
  # (`Ysc.Bookings.WaiverDocument`): every edit changes the waiver hash and
  # makes everyone re-sign on their next visit, so batch edits.
  #
  # - Tabs follow a stay: arrive, live there, leave, and what to do if
  #   something goes wrong. Each rule is stated once, in the tab where it
  #   applies.
  # - Lead with the rule, in short sentences. Bold only the part a skimmer must
  #   not miss. Use `>` for warnings, numbered lists for steps that must be done
  #   in order, and bullets for everything else.
  # - Nothing pre-arrival (payment, packing lists, directions) and nothing the
  #   kiosk already shows elsewhere (Wi-Fi, door code, check-in/out times).
  # - Wrap phone numbers and addresses in backticks; the kiosk emphasizes them.
  # - Facts come from the booking pages' house manual and the check-in and
  #   check-out reminder emails; keep them in step.

  defp tahoe_rule_categories do
    [
      %{id: "welcome", title: "Arrival"},
      %{id: "etiquette", title: "House Rules"},
      %{id: "bears", title: "Bears & Trash"},
      %{id: "parking", title: "Parking & Driving"},
      %{id: "checkout", title: "Departure"},
      %{id: "emergency", title: "Emergency"}
    ]
  end

  defp tahoe_rules do
    checkout = BookingDisplay.checkout_time_label()

    %{
      "welcome" => [
        section("Welcome to the cabin", """
        The YSC has owned this cabin since **1993**. There is no staff or cleaning crew, which is how we keep rates low, so **during your stay you are the cabin's steward.**

        Guests must be accompanied by a member. The member who booked makes sure everyone in their party knows these rules.
        """),
        section("Settling in", """
        - **Beds:** Use your own sheets, pillow, and comforter or sleeping bag. The cabin's comforters are decorative only.
        - **The deck:** An electric bear wire fences it in. See **Bears & Trash** for how to get through.
        - **Gear:** Ski boots go on the laundry room racks. Skis and other gear go in the outside stairwell.
        - **Firewood:** Provided, but it may be damp, so newspaper and kindling help. More wood is stacked **under the parking deck**. Chop only at the wood pile, and leave wood and kindling for the next group.
        - **Heat:** Set the thermostat to **50°F** at night and whenever everyone leaves the cabin.
        """)
      ],
      "etiquette" => [
        section("Quiet hours", """
        **10:00 PM – 7:00 AM.** No noise outside or on the deck after 10 PM. Sound carries on the stairs and in the hallways, so keep it down inside too.

        Drive slowly through the neighborhood.
        """),
        section("No pets, no smoking", """
        **Pets** are not allowed. No exceptions.
        **Smoking and vaping** are not allowed indoors or on the decks.
        """),
        section("Shared spaces", """
        This is a shared club cabin, not a hotel. Keep your things in your room and out of the common areas, and clean up as you go.
        """),
        section("Children", """
        The stairs are steep. Children should not play on or near them.
        """)
      ],
      "bears" => [
        section("Bears are active all year", """
        > Bears here open car doors. **Lock your car every time**, and never leave food or trash outside.
        """),
        section("The electric bear wire", """
        Three wires fence the deck. They won't hurt you, but they must be opened and closed in order.

        **To get onto the deck:**
        1. Unhook the **top** wire by its black handle.
        2. Unhook the middle wire.
        3. Unhook the bottom wire and step through.

        **To close it, at night and whenever you leave:**
        1. Hook the **bottom** wire first.
        2. Hook the middle wire.
        3. Hook the **top** wire last. This turns the barrier back on.

        **Is it on?** The box to the right of the front door should be clicking. If it isn't, reset the switch marked **BW** in the fuse box in the laundry room.

        > All **three outside doors** need their bear wire up at night and whenever the cabin is empty.
        """),
        section("Trash & recycling", """
        - Keep the **bear-proof lids** on the garbage cans at all times.
        - Recycling goes in **blue bags**, inside the bear box next to the cans (not in the cans).
        - Put trash out by **Tuesday evening** for early Wednesday pickup. Don't park in front of the bear box on Wednesday mornings.
        - If the cans are full, take your trash home.
        - In winter, clear snow around the bear box so it can be picked up.
        - Always close the bear box completely.
        """)
      ],
      "parking" => [
        section("Parking", """
        Parking is tight, so **carpool if you can.**

        - Park inside the white stripes to leave room for others.
        - Never block a neighbor's driveway.
        - Be ready to move your car for other members.

        > **No street parking November 1 – May 1.** Cars on the street are towed for snow removal, with steep fines.
        """),
        section("Winter driving", """
        - Carry **snow chains**, or drive a **4WD with snow tires**.
        - Check road and weather conditions before you head out.

        **Caltrans road conditions:** `(800) 427-7623`
        """),
        section("Getting around", """
        **Tahoe Bus Transit:** `(530) 581-6365`
        **Tahoe Taxi:** `(530) 546-3181`
        """)
      ],
      "checkout" => [
        section("Before the last person leaves", """
        Check-out is at **#{checkout}**. These protect the cabin from bears and freezing:

        - **Bear wire up** on all three outside doors.
        - **No food left behind.** Empty the fridge and take food home or secure it in the bear box at the street.
        - **Bear-proof lids** on the garbage cans.
        - **Thermostat at 50°F.**
        - **Lights off** and the front blinds closed.
        """),
        section("Dugnad: leave it better than you found it", """
        *Dugnad* is the Scandinavian tradition of pitching in together. It's how this cabin runs.

        - **Rooms:** Strip your bed, then vacuum and tidy your room.
        - **Club bedding:** If you used any, wash, dry and fold it, and put it away.
        - **Kitchen:** Wash and put away every dish, wipe the counters, and leave it spotless.
        - **Bathrooms and common areas:** Clean them before you go.

        **Supplies:** Vacuum and cleaning supplies are in the boiler room downstairs. Bathroom supplies are in each bathroom's sink cabinet. The full chore list is posted in the cabin.
        """),
        section("If it's broken, fix it", """
        > *"If it's broken, fix it. If it's messy, clean it. The better we take care of it, the better we will like being there."*

        Tell the Cabin Master about anything that needs repair or restocking.
        """)
      ],
      "emergency" =>
        emergency_sections(
          :tahoe,
          {"Placer County", tahoe_local_services()}
        )
    }
  end

  defp tahoe_local_services do
    """
    - Placer County Sheriff (non-emergency): `(530) 581-6300`
    - North Tahoe Fire: `(530) 583-6913`
    - Tahoe Forest Hospital, Truckee: `(530) 587-6011`, emergency department `(530) 582-3206`
    - Poison Control: `1-800-222-1222`
    """
  end

  defp clear_lake_rule_categories do
    [
      %{id: "welcome", title: "Arrival"},
      %{id: "sleeping", title: "Sleeping"},
      %{id: "etiquette", title: "House Rules"},
      %{id: "water", title: "Dock & Boating"},
      %{id: "parking", title: "Parking"},
      %{id: "checkout", title: "Departure"},
      %{id: "emergency", title: "Emergency"}
    ]
  end

  defp clear_lake_rules do
    {summer_window, winter_window} = clear_lake_season_windows()

    %{
      "welcome" => [
        section("Welcome to Clear Lake", """
        Members have run this cabin together since **1963**. There is no staff on site, so everyone pitches in. Enjoy the lake, the pool and the dock, and leave it ready for the next group.
        """),
        section("Keys", """
        The lockbox is on the left side of the single entry door, across the main lawn. Its **4 keys** open the cabin, the pantry, the pool room and the bathrooms. Return them to the lockbox when you leave.
        """),
        section("What's here", """
        - **Private dock:** 100 feet of deep-water swimming, sunbathing and boat mooring.
        - **Social Hall:** Cedar hall with a wood-burning fireplace and dance floor.
        - **Group kitchen:** Industrial stoves and plenty of fridge space.
        """),
        section("Training videos", """
        Haven't watched them yet? The **8 short Clear Lake training videos**, linked in your check-in email, show how to open, run and close the cabin.
        """)
      ],
      "sleeping" => [
        section("Winter (#{winter_window})", """
        Beds are set up indoors in three rooms: two rooms with a queen bed each, and one with a queen and two full-size beds. Each room has bedside tables, lamps, heaters, storage, rugs and coat racks.

        Bring your own linens: sheets, pillowcases, a comforter or sleeping bag, and towels. An extra wool blanket and indoor slippers help in the Social Hall.
        """),
        section("Summer (#{summer_window})", """
        Beds are not set up. Camp on the lawn with your own tent, or sleep indoors on your own setup.

        **Sleeping mats** are in the storage room next to the pool toy room. Wipe them down before and after use.
        """),
        section("Thursday sprinklers", """
        > The lawn sprinklers run on **Thursday mornings**. Staying Wednesday night? Move tents and sleeping gear to the deck or concrete patio first.
        """)
      ],
      "etiquette" => [
        section("Quiet hours", """
        Quiet hours start at **midnight**, so everyone gets a restful night by the lake.
        """),
        section("No pets, no smoking", """
        **No pets** of any kind, to protect the local wildlife.
        **Smoking and vaping** are not allowed indoors or on the decks.
        """),
        section("Kitchen", """
        Sanitize the range top, ovens and counters **before and after** you cook, and wash every dish and utensil you use.

        Cleaning supplies are under the kitchen sink and behind the men's bathroom entry door. Running low? Tell the Cabin Master.
        """),
        section("Drinking water", """
        The spigot by the lawn entry gate is **not drinkable**. Use it for hosing the deck and filling the pools. Every other spigot is safe to drink from. Please don't waste fresh water.
        """)
      ],
      "water" => [
        section("Mooring", """
        Members get free mooring at the private dock. **Email the Cabin Master before you arrive** to arrange it.

        Boat trailers must be parked **off-site**.
        """),
        section("Quagga mussel inspection", """
        > Every boat needs a **mandatory Quagga mussel inspection** before it launches. Lake County fines violations **$1,000**.
        """)
      ],
      "parking" => [
        section("Parking", """
        Park **parallel** in the lot along the water line, as close to the next car as you can.

        - Pick your spot by when you're leaving. Leaving early on Sunday? Don't park at the back, or you'll be blocked in.
        - Never block the driveway or the neighbors' access.
        """)
      ],
      "checkout" => [
        section("Lock up", """
        Before you leave, lock:

        - The main cabin
        - The pantry
        - The pool room
        - The men's and women's bathrooms

        > Put all **4 keys** back in the lockbox on the left side of the single entry door.
        """),
        section("Clean up", """
        - **Kitchen:** Sanitize the range top, ovens and counters. Wash and put away every dish.
        - **Dishwasher:** Empty it before you go.
        - **Sleeping mats:** Wipe them down and stack them neatly in the storage room next to the pool toy room.
        - **Garbage:** Take all trash to the dumpsters. The padlock code is in your check-in email.
        """),
        section("Closing checklist", """
        Use the printed **CLOSING** checklist in the Cabin Master Room to shut the cabin down properly.
        """)
      ],
      "emergency" =>
        emergency_sections(
          :clear_lake,
          {"Lake County", clear_lake_local_services()}
        )
    }
  end

  defp clear_lake_local_services do
    """
    - Lake County Sheriff (non-emergency): `(707) 263-2690`
    - Kelseyville Fire (non-emergency): `(707) 279-4268`
    - Sutter Lakeside Hospital, Lakeport (24-hour emergency): `(707) 262-5000`, `5176 Hill Road East`
    - Poison Control: `1-800-222-1222`
    """
  end

  defp clear_lake_season_windows do
    seasons = SeasonCache.get_all_for_property(:clear_lake)

    winter = Enum.find(seasons, &SeasonHelpers.winter_sleeping_season?/1)
    summer = Enum.find(seasons, &SeasonHelpers.summer_sleeping_season?/1)

    {
      SeasonHelpers.format_season_window(summer) || "May 1 – Oct 31",
      SeasonHelpers.format_season_window(winter) || "Nov 1 – Apr 30"
    }
  end

  # 911 first, with the address a caller needs to give; then the Cabin Master;
  # then local non-emergency numbers.
  #
  # The Cabin Master section names only the property mailbox, which doesn't
  # change when the role changes hands: this text is part of the signed waiver,
  # so a person's name or phone here would make everyone re-sign whenever the
  # Cabin Master changes. The kiosk shows the current name and phone from the
  # API's structured `cabin_master` field instead.
  defp emergency_sections(property, {county, local_services}) do
    [
      section("Call 911", """
      > **Call 911** for any life-threatening emergency.

      **Cabin address:** `#{PropertyDisplay.address(property)}`

      Cell service can be limited at the cabin.
      """),
      section("Cabin Master", """
      For repairs, supplies or anything else at the cabin, contact the Cabin Master.

      **Email:** `#{CabinMaster.email(property)}`
      """),
      section("Local services (#{county})", local_services)
    ]
  end

  defp section(title, content),
    do: %{title: title, content: String.trim(content)}
end
