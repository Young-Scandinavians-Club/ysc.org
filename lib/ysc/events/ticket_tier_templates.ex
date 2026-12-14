defmodule Ysc.Events.TicketTierTemplates do
  @moduledoc """
  Starting points for the ticket tiers admins create most often.

  A template is not stored. The admin picks one, sets prices and a few
  options, and `Ysc.Events.create_ticket_tiers_from_template/3` inserts the
  resulting tiers on the event.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Ysc.Events.AttendeeQuestion
  alias Ysc.MoneyHelper

  @pacific "America/Los_Angeles"
  @default_meal_options "Meat\nFish\nVegetarian"
  @price_fields [
    :member_price,
    :guest_price,
    :early_bird_member_price,
    :early_bird_guest_price
  ]
  @early_bird_key "early_bird_member_and_guest"

  @templates [
    %{
      key: "member_and_guest",
      title: "Member + Guest",
      description: "One members-only tier and one guest-of-member tier.",
      tier_names: ["Member", "Guest of Member"]
    },
    %{
      key: "member_and_guest_registration",
      title: "Member + Guest, with names",
      description:
        "The same two tiers, collecting each attendee's name and email.",
      tier_names: ["Member", "Guest of Member"]
    },
    %{
      key: "member_and_guest_meal",
      title: "Member + Guest, with a meal choice",
      description: "The same two tiers, plus name, email, and a food option.",
      tier_names: ["Member", "Guest of Member"]
    },
    %{
      key: @early_bird_key,
      title: "Member + Guest, with early bird",
      description:
        "Member and guest tiers, plus matching early-bird tiers that end on a date you choose.",
      tier_names: [
        "Early Bird Member",
        "Early Bird Guest",
        "Member",
        "Guest of Member"
      ]
    }
  ]

  @primary_key false
  embedded_schema do
    field :template_key, :string
    field :pricing, Ecto.Enum, values: [:paid, :free], default: :paid
    field :member_price, Money.Ecto.Composite.Type
    field :guest_price, Money.Ecto.Composite.Type
    field :early_bird_member_price, Money.Ecto.Composite.Type
    field :early_bird_guest_price, Money.Ecto.Composite.Type
    field :early_bird_end_date, :utc_datetime
    field :standard_after_early_bird, :boolean, default: true
    field :max_per_buyer, :integer
    field :requires_registration, :boolean, default: false
    field :include_meal, :boolean, default: false
    field :meal_options_text, :string, default: @default_meal_options
    field :include_dietary, :boolean, default: false
  end

  @doc "The templates, in the order shown to admins."
  def list, do: @templates

  @doc "Looks up a template by its string key."
  def get(key) when is_binary(key), do: Enum.find(@templates, &(&1.key == key))
  def get(_key), do: nil

  @doc "Whether `key` is one of the templates."
  def valid_key?(key), do: get(key) != nil

  @doc "Tier names a template will create, in sale order."
  def tier_names(key) do
    case get(key) do
      %{tier_names: names} -> names
      _ -> []
    end
  end

  @doc "The meal choices filled in when an admin turns on the food option."
  def default_meal_options, do: @default_meal_options

  @doc """
  Form values applied when the admin switches to `template_key`.

  Prices the admin already typed are left alone.
  """
  def ui_defaults("member_and_guest") do
    %{
      "requires_registration" => "false",
      "include_meal" => "false",
      "include_dietary" => "false"
    }
  end

  def ui_defaults("member_and_guest_registration") do
    %{
      "requires_registration" => "true",
      "include_meal" => "false",
      "include_dietary" => "false"
    }
  end

  def ui_defaults("member_and_guest_meal") do
    %{
      "requires_registration" => "true",
      "include_meal" => "true",
      "include_dietary" => "false",
      "meal_options_text" => @default_meal_options
    }
  end

  def ui_defaults(@early_bird_key) do
    %{
      "requires_registration" => "false",
      "include_meal" => "false",
      "include_dietary" => "false",
      "standard_after_early_bird" => "true"
    }
  end

  def ui_defaults(_key), do: %{}

  @doc """
  Puts `template_key` onto form params, accepting atom or string keys.
  """
  def put_template_key(attrs, template_key) when is_map(attrs) do
    attrs
    |> stringify_keys()
    |> Map.put("template_key", normalize_key(template_key))
  end

  @doc "Initial form values for the quick setup modal."
  def opening_attrs(template_key) do
    key =
      if valid_key?(template_key), do: template_key, else: "member_and_guest"

    %{
      "template_key" => key,
      "pricing" => "paid",
      "meal_options_text" => @default_meal_options,
      "standard_after_early_bird" => "true"
    }
    |> Map.merge(ui_defaults(key))
  end

  @doc "Today's calendar date in Pacific time, which is how sale days are picked."
  def pacific_today do
    DateTime.utc_now()
    |> DateTime.shift_zone!(@pacific)
    |> DateTime.to_date()
  end

  @doc """
  Changeset for the quick setup form.

  `event` is the event the tiers will belong to. Its start date limits how
  late early bird pricing can run.
  """
  def changeset(data \\ %__MODULE__{}, attrs, opts \\ []) when is_map(attrs) do
    event = Keyword.get(opts, :event)

    attrs =
      attrs
      |> stringify_keys()
      |> drop_prices_when_free()
      |> normalize_prices()
      |> blank_to_nil("max_per_buyer")
      |> normalize_end_date()

    data
    |> cast(attrs, [
      :template_key,
      :pricing,
      :member_price,
      :guest_price,
      :early_bird_member_price,
      :early_bird_guest_price,
      :early_bird_end_date,
      :standard_after_early_bird,
      :max_per_buyer,
      :requires_registration,
      :include_meal,
      :meal_options_text,
      :include_dietary
    ])
    |> registration_for_meal()
    |> truncate_end_date()
    |> validate_required([:template_key, :pricing])
    |> validate_inclusion(:template_key, Enum.map(@templates, & &1.key))
    |> validate_paid_prices()
    |> validate_number(:max_per_buyer, greater_than: 0)
    |> validate_meal()
    |> validate_early_bird_window(event)
  end

  @doc """
  The attribute maps `Ysc.Events.create_ticket_tiers_from_template/3` inserts.

  Call this with a valid changeset. Question ids are assigned when each tier
  is inserted, so two tiers never share an attendee-question id.
  """
  def tier_attrs(%Ecto.Changeset{} = changeset, event_id) do
    data = apply_changes(changeset)
    window = sale_window(data)
    questions = question_attrs(data)

    data
    |> tier_blueprints()
    |> Enum.map(&tier_attr(&1, event_id, data, window, questions))
  end

  @doc """
  Form params that round-trip a changeset through `changeset/3`.

  Used so a save keeps prices and dates that were not in the last request
  because their inputs were hidden.
  """
  def form_attrs(%Ecto.Changeset{} = changeset) do
    data = apply_changes(changeset)

    %{
      "template_key" => data.template_key,
      "pricing" => data.pricing,
      "member_price" => data.member_price,
      "guest_price" => data.guest_price,
      "early_bird_member_price" => data.early_bird_member_price,
      "early_bird_guest_price" => data.early_bird_guest_price,
      "early_bird_end_date" => data.early_bird_end_date,
      "standard_after_early_bird" => data.standard_after_early_bird,
      "max_per_buyer" => data.max_per_buyer,
      "requires_registration" => data.requires_registration,
      "include_meal" => data.include_meal,
      "meal_options_text" => data.meal_options_text,
      "include_dietary" => data.include_dietary
    }
  end

  defp tier_blueprints(%{template_key: @early_bird_key}) do
    [
      blueprint(
        "Early Bird Member",
        "members_only",
        :early_bird_member_price,
        true
      ),
      blueprint(
        "Early Bird Guest",
        "member_guests",
        :early_bird_guest_price,
        true
      ),
      blueprint("Member", "members_only", :member_price, false),
      blueprint("Guest of Member", "member_guests", :guest_price, false)
    ]
  end

  defp tier_blueprints(_data) do
    [
      blueprint("Member", "members_only", :member_price, false),
      blueprint("Guest of Member", "member_guests", :guest_price, false)
    ]
  end

  defp blueprint(name, audience, price_field, early_bird?) do
    %{
      name: name,
      audience: audience,
      price_field: price_field,
      guest?: audience == "member_guests",
      early_bird?: early_bird?
    }
  end

  defp tier_attr(
         blueprint,
         event_id,
         data,
         {early_end, standard_start},
         questions
       ) do
    attrs = %{
      "name" => blueprint.name,
      "type" => tier_type(data),
      "event_id" => event_id,
      "sale_audience" => blueprint.audience,
      "requires_registration" => data.requires_registration == true,
      "quantity" => nil
    }

    attrs =
      if data.pricing == :paid do
        Map.put(attrs, "price", Map.fetch!(data, blueprint.price_field))
      else
        attrs
      end

    attrs =
      if blueprint.guest? and is_integer(data.max_per_buyer) do
        Map.put(attrs, "max_per_buyer", data.max_per_buyer)
      else
        attrs
      end

    attrs =
      cond do
        blueprint.early_bird? ->
          Map.put(attrs, "end_date", early_end)

        data.template_key == @early_bird_key and not is_nil(standard_start) ->
          Map.put(attrs, "start_date", standard_start)

        true ->
          attrs
      end

    if questions == [] do
      attrs
    else
      Map.put(attrs, "attendee_questions", questions)
    end
  end

  defp tier_type(%{pricing: :free}), do: "free"
  defp tier_type(_data), do: "paid"

  defp sale_window(
         %{template_key: @early_bird_key, early_bird_end_date: %DateTime{} = dt} =
           data
       ) do
    day = pacific_day(dt)

    standard_start =
      if data.standard_after_early_bird do
        day |> Date.add(1) |> pacific_start_of_day()
      else
        nil
      end

    {pacific_end_of_day(day), standard_start}
  end

  defp sale_window(_data), do: {nil, nil}

  defp question_attrs(%{include_meal: true} = data) do
    meal = %{
      "label" => "Meal choice",
      "type" => "select",
      "required" => true,
      "options_text" => data.meal_options_text || @default_meal_options
    }

    if data.include_dietary, do: [meal, dietary_attrs()], else: [meal]
  end

  defp question_attrs(_data), do: []

  defp dietary_attrs do
    %{attrs: attrs} =
      Enum.find(AttendeeQuestion.presets(), &(&1.key == "dietary"))

    %{
      "label" => attrs.label,
      "help_text" => attrs.help_text,
      "type" => attrs.type,
      "required" => attrs.required
    }
  end

  defp registration_for_meal(changeset) do
    if get_field(changeset, :include_meal) do
      put_change(changeset, :requires_registration, true)
    else
      changeset
    end
  end

  defp validate_paid_prices(changeset) do
    if get_field(changeset, :pricing) == :paid do
      changeset
      |> validate_price_present(:member_price)
      |> validate_price_present(:guest_price)
      |> validate_early_bird_prices()
    else
      changeset
    end
  end

  defp validate_early_bird_prices(changeset) do
    if early_bird?(changeset) do
      changeset
      |> validate_price_present(:early_bird_member_price)
      |> validate_price_present(:early_bird_guest_price)
    else
      changeset
    end
  end

  defp validate_price_present(changeset, field) do
    cond do
      Keyword.has_key?(changeset.errors, field) ->
        changeset

      is_nil(get_field(changeset, field)) ->
        add_error(changeset, field, "is required")

      true ->
        validate_non_negative_money(changeset, field)
    end
  end

  defp validate_non_negative_money(changeset, field) do
    case get_field(changeset, field) do
      %Money{amount: amount, currency: :USD} ->
        if Decimal.compare(amount, 0) == :lt do
          add_error(changeset, field, "must be greater than or equal to 0")
        else
          changeset
        end

      %Money{} ->
        add_error(changeset, field, "must be in USD")

      _ ->
        changeset
    end
  end

  defp validate_meal(changeset) do
    if get_field(changeset, :include_meal) do
      options = meal_options(get_field(changeset, :meal_options_text))

      cond do
        length(options) < 2 ->
          add_error(changeset, :meal_options_text, "add at least two choices")

        Enum.any?(options, &(String.length(&1) > 120)) ->
          add_error(
            changeset,
            :meal_options_text,
            "each choice must be 120 characters or fewer"
          )

        true ->
          changeset
      end
    else
      changeset
    end
  end

  defp meal_options(text) when is_binary(text) do
    text
    |> String.split(["\r\n", "\n"], trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp meal_options(_text), do: []

  defp validate_early_bird_window(changeset, event) do
    if early_bird?(changeset) do
      cond do
        Keyword.has_key?(changeset.errors, :early_bird_end_date) ->
          changeset

        is_nil(get_field(changeset, :early_bird_end_date)) ->
          add_error(
            changeset,
            :early_bird_end_date,
            "pick the last day of early bird pricing"
          )

        true ->
          day = changeset |> get_field(:early_bird_end_date) |> pacific_day()

          changeset
          |> validate_not_past(day)
          |> validate_before_event(day, event_day(event))
      end
    else
      changeset
    end
  end

  defp validate_not_past(changeset, %Date{} = day) do
    if Date.compare(day, pacific_today()) == :lt do
      add_error(changeset, :early_bird_end_date, "must be today or later")
    else
      changeset
    end
  end

  defp validate_before_event(changeset, %Date{} = day, %Date{} = event_day) do
    if Date.compare(day, event_day) == :lt do
      changeset
    else
      add_error(
        changeset,
        :early_bird_end_date,
        "must be before the event starts"
      )
    end
  end

  defp validate_before_event(changeset, _day, _event_day), do: changeset

  defp early_bird?(changeset),
    do: get_field(changeset, :template_key) == @early_bird_key

  defp event_day(%{start_date: %DateTime{} = start_date}),
    do: DateTime.to_date(start_date)

  defp event_day(%{start_date: %Date{} = start_date}), do: start_date
  defp event_day(_event), do: nil

  defp truncate_end_date(changeset) do
    case get_change(changeset, :early_bird_end_date) do
      %DateTime{} = dt ->
        put_change(
          changeset,
          :early_bird_end_date,
          DateTime.truncate(dt, :second)
        )

      _ ->
        changeset
    end
  end

  defp drop_prices_when_free(attrs) do
    if attrs["pricing"] in ["free", :free] do
      Map.drop(attrs, Enum.map(@price_fields, &Atom.to_string/1))
    else
      attrs
    end
  end

  defp normalize_prices(attrs) do
    Enum.reduce(@price_fields, attrs, fn field, acc ->
      normalize_price(acc, Atom.to_string(field))
    end)
  end

  defp normalize_price(attrs, key) do
    case Map.get(attrs, key) do
      %Money{} = money ->
        Map.put(attrs, key, money)

      value when is_binary(value) ->
        case String.trim(value) do
          "" ->
            Map.put(attrs, key, nil)

          trimmed ->
            case MoneyHelper.parse_money(trimmed) do
              %Money{} = money -> Map.put(attrs, key, money)
              _ -> Map.put(attrs, key, trimmed)
            end
        end

      _ ->
        attrs
    end
  end

  defp blank_to_nil(attrs, key) do
    case Map.get(attrs, key) do
      value when value in [nil, ""] -> Map.put(attrs, key, nil)
      _ -> attrs
    end
  end

  defp normalize_end_date(attrs) do
    key = "early_bird_end_date"

    case Map.get(attrs, key) do
      "" -> Map.put(attrs, key, nil)
      %Date{} = day -> Map.put(attrs, key, pacific_end_of_day(day))
      _ -> attrs
    end
  end

  defp pacific_day(%DateTime{} = dt) do
    dt
    |> DateTime.shift_zone!(@pacific)
    |> DateTime.to_date()
  end

  defp pacific_end_of_day(%Date{} = day) do
    day
    |> DateTime.new!(~T[23:59:59], @pacific)
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.truncate(:second)
  end

  defp pacific_start_of_day(%Date{} = day) do
    day
    |> DateTime.new!(~T[00:00:00], @pacific)
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.truncate(:second)
  end

  defp stringify_keys(attrs) when is_map(attrs) do
    Map.new(attrs, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} -> {key, value}
    end)
  end

  defp normalize_key(key) when is_binary(key), do: key

  defp normalize_key(key) when is_atom(key) and not is_nil(key),
    do: Atom.to_string(key)

  defp normalize_key(_key), do: nil
end
