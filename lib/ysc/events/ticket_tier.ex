defmodule Ysc.Events.TicketTier do
  @moduledoc """
  Ticket tier schema and changesets.

  Defines the TicketTier database schema, validations, and changeset functions
  for ticket tier data manipulation.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]
  schema "ticket_tiers" do
    field :name, :string
    field :description, :string

    field :type, Ysc.Events.TicketTierType

    field :price, Money.Ecto.Composite.Type, default_currency: :USD
    field :quantity, :integer
    field :unlimited_quantity, :boolean, virtual: true

    # When true, every ticket needs an attendee's first name, last name and
    # email attached to it ("registration"). Independent of
    # `attendee_questions`, which may be used on their own.
    field :requires_registration, :boolean

    # Extra questions asked per ticket at checkout, e.g. dietary restrictions.
    # See `Ysc.Events.AttendeeQuestion` and `Ysc.Events.AttendeeInfo`.
    embeds_many :attendee_questions, Ysc.Events.AttendeeQuestion,
      on_replace: :delete

    # When true, purchasing is restricted based on the buyer's membership plan.
    # See `Ysc.Events.MemberOnlyTickets` for the per-plan rules.
    field :member_only, :boolean, default: false

    # Who the tier is sold to. `:public` tiers need no membership; see
    # `Ysc.Events.TierAudience`. `member_only` is kept in sync with
    # `:members_only` by the changeset.
    field :sale_audience, Ecto.Enum,
      values: [:member_guests, :members_only, :public],
      default: :member_guests

    # Max tickets of this tier one buyer may hold per event (nil = no limit).
    # See `Ysc.Events.TierPurchaseLimits`.
    field :max_per_buyer, :integer

    # Sale window: real UTC instants picked in the admin UI as Pacific days
    field :start_date, Ysc.Ecto.DateKind, kind: :pacific_anchored_datetime
    field :end_date, Ysc.Ecto.DateKind, kind: :pacific_anchored_datetime

    belongs_to :event, Ysc.Events.Event, foreign_key: :event_id, references: :id

    field :lock_version, :integer, default: 1

    timestamps()
  end

  # Checkout lock re-read (`BookingLocker.lock_selected_ticket_tiers/2`).
  # Enough to validate sale window, audience, capacity, price, and guest
  # eligibility. Omits `lock_version` / `description` — FOR UPDATE locks the
  # row regardless of selected columns, and checkout never updates the tier.
  @booking_fields [
    :id,
    :event_id,
    :name,
    :type,
    :price,
    :quantity,
    :requires_registration,
    :member_only,
    :sale_audience,
    :max_per_buyer,
    :start_date,
    :end_date,
    :attendee_questions
  ]

  @doc false
  def booking_fields, do: @booking_fields

  @doc """
  Creates a changeset for the TicketTier schema.
  """
  def changeset(ticket_tier, attrs \\ %{}) do
    # Normalize empty strings to nil for date fields before casting
    normalized_attrs =
      attrs
      |> normalize_date_field(:start_date)
      |> normalize_date_field(:end_date)
      |> normalize_description()

    ticket_tier
    |> cast(normalized_attrs, [
      :name,
      :description,
      :type,
      :quantity,
      :unlimited_quantity,
      :price,
      :requires_registration,
      :member_only,
      :sale_audience,
      :max_per_buyer,
      :start_date,
      :end_date,
      :event_id,
      :lock_version
    ])
    |> sync_sale_audience(audience_supplied?(normalized_attrs))
    |> cast_embed(:attendee_questions,
      with: &Ysc.Events.AttendeeQuestion.changeset/2,
      sort_param: :attendee_questions_sort,
      drop_param: :attendee_questions_drop
    )
    |> validate_required([
      :name,
      :type,
      :event_id
    ])
    |> validate_attendee_questions_limit()
    |> validate_public_collects_buyer_only()
    |> validate_unique_question_labels()
    |> enforce_free_price()
    |> validate_required_price()
    |> validate_quantity()
    |> validate_number(:max_per_buyer, greater_than: 0)
    |> check_constraint(:max_per_buyer, name: :max_per_buyer_positive)
    |> validate_datetime_order()
    |> validate_money(:price)
    |> optimistic_lock(:lock_version)
    |> foreign_key_constraint(:event_id)
  end

  # `sale_audience` is the source of truth; `member_only` mirrors
  # `:members_only` for the member-only purchase rules. A caller that only
  # toggles the legacy `member_only` flag still lands on a consistent audience.
  defp sync_sale_audience(changeset, audience_supplied?) do
    audience_change = get_change(changeset, :sale_audience)
    member_only_change = get_change(changeset, :member_only)

    cond do
      # An explicit audience wins even when it equals the current value (Ecto
      # then records no change), e.g. a form that switched to "Members only"
      # and back still carries `member_only: true`.
      audience_change != nil or audience_supplied? ->
        put_change(
          changeset,
          :member_only,
          get_field(changeset, :sale_audience) == :members_only
        )

      member_only_change == true ->
        put_change(changeset, :sale_audience, :members_only)

      member_only_change == false &&
          get_field(changeset, :sale_audience) == :members_only ->
        put_change(changeset, :sale_audience, :member_guests)

      true ->
        changeset
    end
  end

  # Guests give a name and email at checkout and nothing per ticket, so a
  # tier sold to the public can't depend on attendee details.
  defp validate_public_collects_buyer_only(changeset) do
    needs_details? =
      get_field(changeset, :requires_registration) == true or
        List.wrap(get_field(changeset, :attendee_questions)) != []

    if get_field(changeset, :sale_audience) == :public and needs_details? do
      add_error(
        changeset,
        :sale_audience,
        "Public tickets only collect the buyer's name and email. Turn off per-ticket details and questions first."
      )
    else
      changeset
    end
  end

  defp audience_supplied?(attrs) do
    value = Map.get(attrs, :sale_audience) || Map.get(attrs, "sale_audience")
    value not in [nil, ""]
  end

  @max_attendee_questions 10

  defp validate_attendee_questions_limit(changeset) do
    questions = get_field(changeset, :attendee_questions) || []

    if length(questions) > @max_attendee_questions do
      add_error(
        changeset,
        :attendee_questions,
        "a tier can have at most #{@max_attendee_questions} questions"
      )
    else
      changeset
    end
  end

  # Exports and CSV columns key answers by label, so labels must be distinct.
  defp validate_unique_question_labels(changeset) do
    labels =
      changeset
      |> get_field(:attendee_questions)
      |> List.wrap()
      |> Enum.map(&String.downcase(&1.label || ""))
      |> Enum.reject(&(&1 == ""))

    if length(labels) == length(Enum.uniq(labels)) do
      changeset
    else
      add_error(
        changeset,
        :attendee_questions,
        "each question needs a different name"
      )
    end
  end

  # Normalize description: empty string and literal "nil" string -> nil
  defp normalize_description(attrs) do
    case {Map.get(attrs, "description"), Map.get(attrs, :description)} do
      {val, _} when val in ["", "nil"] ->
        put_description_nil(attrs, "description")

      {_, val} when val in ["", "nil"] ->
        put_description_nil(attrs, :description)

      _ ->
        attrs
    end
  end

  defp put_description_nil(attrs, key) do
    attrs
    |> Map.delete("description")
    |> Map.delete(:description)
    |> Map.put(key, nil)
  end

  # Normalize empty strings and invalid date strings to nil for date fields
  defp normalize_date_field(attrs, field) when is_atom(field) do
    field_str = Atom.to_string(field)
    value = Map.get(attrs, field_str) || Map.get(attrs, field)

    case value do
      "" ->
        Map.put(attrs, field_str, nil)

      nil ->
        attrs

      value when is_binary(value) ->
        # Try to parse the date string, if it fails, set to nil
        case DateTime.from_iso8601(value) do
          {:ok, _datetime, _offset} -> attrs
          {:error, _} -> Map.put(attrs, field_str, nil)
        end

      _ ->
        attrs
    end
  end

  # Custom validation for price field - required for paid types only
  # Donation types allow nil price (user sets arbitrary amount)
  defp validate_required_price(changeset) do
    type = get_field(changeset, :type)
    price = get_field(changeset, :price)

    case {type, price} do
      {:free, _} -> changeset
      {"free", _} -> changeset
      {:donation, _} -> changeset
      {"donation", _} -> changeset
      {_, nil} -> add_error(changeset, :price, "is required for paid tickets")
      {_, ""} -> add_error(changeset, :price, "is required for paid tickets")
      _ -> changeset
    end
  end

  # Ensure FREE ticket tiers always have price set to 0 USD
  defp enforce_free_price(changeset) do
    case get_field(changeset, :type) do
      :free -> put_change(changeset, :price, Money.new(0, :USD))
      "free" -> put_change(changeset, :price, Money.new(0, :USD))
      _ -> changeset
    end
  end

  # Custom validation for quantity field - must be positive when present, nil means infinite
  # Convert 0 to nil to treat it as unlimited
  defp validate_quantity(changeset) do
    quantity = get_field(changeset, :quantity)

    case quantity do
      nil ->
        changeset

      0 ->
        put_change(changeset, :quantity, nil)

      quantity when is_integer(quantity) and quantity > 0 ->
        changeset

      quantity when is_integer(quantity) and quantity < 0 ->
        add_error(changeset, :quantity, "must be greater than or equal to 0")

      _ ->
        changeset
    end
  end

  # Custom validation for money field
  defp validate_money(changeset, field) do
    validate_change(changeset, field, fn _field, value ->
      case value do
        %Money{currency: :USD} = money when money.amount >= 0 ->
          []

        %Money{currency: currency} when currency != :USD ->
          [{field, "must be in USD"}]

        %Money{amount: amount} when amount < 0 ->
          [{field, "must be greater than or equal to 0"}]

        nil ->
          []

        _ ->
          [{field, "invalid money format"}]
      end
    end)
  end

  # Private function to validate that end_date is after start_date if both are present
  defp validate_datetime_order(changeset) do
    case {get_field(changeset, :start_date), get_field(changeset, :end_date)} do
      {start_date, end_date}
      when not is_nil(start_date) and not is_nil(end_date) ->
        if DateTime.compare(end_date, start_date) == :gt do
          changeset
        else
          add_error(changeset, :end_date, "must be after start date")
        end

      _ ->
        changeset
    end
  end
end
