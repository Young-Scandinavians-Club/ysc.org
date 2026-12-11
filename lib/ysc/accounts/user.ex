defmodule Ysc.Accounts.User do
  @moduledoc """
  User schema and changesets.

  Defines the User database schema, validations, and changeset functions
  for user data manipulation.
  """
  use Ecto.Schema
  use Flop.Schema
  import Ecto.Changeset
  import Ecto.Query

  @type t :: %__MODULE__{}

  alias Ysc.Extensions.PhoneNumber
  alias Ysc.Accounts.{Address, Email, FamilyMember, SignupApplication, User}

  @flop_options [
    filterable: [
      :email,
      :first_name,
      :last_name,
      :phone_number,
      :state,
      :role,
      :board_position,
      :membership_type
    ],
    sortable: [
      :email,
      :first_name,
      :last_name,
      :state,
      :role,
      :membership_type,
      :application_date,
      :subscription_start
    ],
    default_limit: 50,
    max_limit: 200,
    default_order: %{
      order_by: [:first_name, :last_name],
      order_directions: [:asc, :asc]
    }
  ]

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]
  schema "users" do
    field :email, :string
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true, default: nil
    field :confirmed_at, :utc_datetime

    field :state, UserAccountState
    field :role, UserAccountRole

    field :board_position, BoardMemberPosition
    field :board_bio, :string

    field :first_name, :string, redact: true
    field :last_name, :string, redact: true
    field :phone_number, :string, redact: true
    field :date_of_birth, :date

    has_one :registration_form, SignupApplication
    has_one :billing_address, Address, foreign_key: :user_id
    has_many :family_members, FamilyMember, on_replace: :delete

    belongs_to :primary_user, User, foreign_key: :primary_user_id
    has_many :sub_accounts, User, foreign_key: :primary_user_id

    field :family_relationship, FamilyMemberType

    field :most_connected_country, :string
    field :lifetime_membership_awarded_at, :utc_datetime
    field :stripe_id, :string
    field :quickbooks_customer_id, :string

    field :membership_type, :string, virtual: true
    field :application_date, :utc_datetime, virtual: true
    field :subscription_start, :utc_datetime, virtual: true

    # Notification preferences (email). Newsletter state lives in newsletter_subscribers; this is virtual for form only.
    field :newsletter_notifications, :boolean, virtual: true
    field :event_notifications, :boolean, default: true
    field :account_notifications, :boolean, default: true

    # SMS notification preferences
    field :account_notifications_sms, :boolean, default: true
    field :event_notifications_sms, :boolean, default: true

    has_one :default_membership_payment_method, Ysc.Payments.PaymentMethod,
      foreign_key: :user_id,
      where: [is_default: true]

    has_many :payment_methods, Ysc.Payments.PaymentMethod, foreign_key: :user_id

    has_many :subscriptions, Ysc.Subscriptions.Subscription,
      foreign_key: :user_id

    has_many :auth_events, Ysc.Accounts.AuthEvent

    has_many :expense_reports, Ysc.ExpenseReports.ExpenseReport,
      foreign_key: :user_id

    has_many :bank_accounts, Ysc.ExpenseReports.BankAccount,
      foreign_key: :user_id

    has_many :user_notes, Ysc.Accounts.UserNote, foreign_key: :user_id
    has_many :passkeys, Ysc.Accounts.UserPasskey, foreign_key: :user_id

    belongs_to :current_avatar, Ysc.Avatars.Avatar
    has_many :avatars, Ysc.Avatars.Avatar

    field :display_name, :string, virtual: true
    field :payment_id, :string, virtual: true
    field :sms_opt_in, :boolean, virtual: true

    # Verification timestamps
    field :email_verified_at, :utc_datetime
    field :phone_verified_at, :utc_datetime
    field :password_set_at, :utc_datetime
    field :passkey_prompt_dismissed_at, :utc_datetime

    # Set when a WP-migrated user completes the post-migration onboarding wizard.
    # Nil means the wizard is pending; non-nil means it has been completed.
    # Existing/new non-migrated users have this pre-populated by the migration or
    # the account setup flow, so they are never shown the wizard.
    field :post_migration_onboarding_completed_at, :utc_datetime

    timestamps()
  end

  @spec registration_changeset(
          {map(), map()}
          | %{
              :__struct__ =>
                atom() | %{:__changeset__ => map(), optional(any()) => any()},
              optional(atom()) => any()
            },
          :invalid
          | %{
              optional(:__struct__) => none(),
              optional(atom() | binary()) => any()
            }
        ) :: Ecto.Changeset.t()
  @doc """
  A user changeset for registration.

  It is important to validate the length of both email and password.
  Otherwise databases may truncate the email without warnings, which
  could lead to unpredictable or insecure behaviour. Long passwords may
  also be very expensive to hash for certain algorithms.

  ## Options

    * `:hash_password` - Hashes the password so it can be stored securely
      in the database and ensures the password field is cleared to prevent
      leaks in the logs. If password hashing is not needed and clearing the
      password field is not desired (like when using this changeset for
      validations on a LiveView form), this option can be set to `false`.
      Defaults to `true`.

    * `:validate_email` - Validates the uniqueness of the email, in case
      you don't want to validate the uniqueness of the email (like when
      using this changeset for validations on a LiveView form before
      submitting the form), this option can be set to `false`.
      Defaults to `true`.

    * `:require_password` - Requires password validation during registration.
      Defaults to `false` for application-only registration.

  Public membership signup (`Accounts.register_user/1`) strips password
  fields before calling this changeset. Do not persist a client-supplied
  password on that path (Finding 85).
  """
  def registration_changeset(user, attrs, opts \\ []) do
    require_password = Keyword.get(opts, :require_password, false)

    user
    |> cast(attrs, [
      :email,
      :password,
      :first_name,
      :last_name,
      :phone_number,
      :most_connected_country,
      :sms_opt_in,
      :date_of_birth
    ])
    |> validate_length(:first_name, min: 1, max: 150)
    |> validate_length(:last_name, min: 1, max: 150)
    |> validate_required([:first_name, :last_name])
    |> validate_email(opts)
    |> validate_password_optional(opts, require_password)
    |> validate_phone_optional(opts)
    |> set_sms_notifications_from_opt_in(attrs)
    |> cast_assoc(:registration_form,
      with: &SignupApplication.registration_application_changeset/2,
      opts: opts
    )
    |> copy_date_of_birth_from_application()
    |> cast_assoc(
      :family_members,
      with: &FamilyMember.family_member_changeset/2,
      sort_param: :family_members_order,
      drop_param: :family_members_delete,
      opts: opts
    )
  end

  @doc """
  A user changeset for sub-account registration via family invite.

  Similar to registration_changeset but:
  - Sets primary_user_id from invite
  - Sets state to :active (sub-accounts don't need approval)
  - Password is optional (can be set later)
  """
  def sub_account_registration_changeset(
        user,
        attrs,
        primary_user_id,
        opts \\ []
      ) do
    require_password = Keyword.get(opts, :require_password, false)

    user
    |> cast(attrs, [
      :email,
      :password,
      :first_name,
      :last_name,
      :phone_number,
      :most_connected_country,
      :sms_opt_in,
      :date_of_birth,
      :family_relationship
    ])
    |> put_change(:primary_user_id, primary_user_id)
    |> put_change(:state, :active)
    |> validate_length(:first_name, min: 1, max: 150)
    |> validate_length(:last_name, min: 1, max: 150)
    |> validate_required([:first_name, :last_name, :date_of_birth])
    |> validate_email(opts)
    |> set_password_set_at_if_password_provided(opts)
    |> validate_password_optional(opts, require_password)
    |> validate_phone_optional(opts)
    |> set_sms_notifications_from_opt_in(attrs)
    |> validate_date_of_birth()
  end

  @doc """
  Changeset for phone number and SMS opt-in only.

  Used by `Accounts.update_user_phone_and_sms/2` and the account-setup phone
  step. Must not cast email, password, name, or other profile fields —
  those belong on their own verified flows (Finding 93).
  """
  def phone_and_sms_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:phone_number, :sms_opt_in])
    |> validate_phone_optional(opts)
    |> set_sms_notifications_from_opt_in(attrs)
  end

  @spec update_user_changeset(
          {map(), map()}
          | %{
              :__struct__ =>
                atom() | %{:__changeset__ => map(), optional(any()) => any()},
              optional(atom()) => any()
            },
          :invalid
          | %{
              optional(:__struct__) => none(),
              optional(atom() | binary()) => any()
            }
        ) :: Ecto.Changeset.t()
  def update_user_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [
      :state,
      :role,
      :first_name,
      :last_name,
      :phone_number,
      :most_connected_country,
      :board_position,
      :board_bio,
      :stripe_id,
      :quickbooks_customer_id,
      :lifetime_membership_awarded_at,
      :date_of_birth,
      :passkey_prompt_dismissed_at
    ])
    |> validate_length(:first_name, min: 1, max: 150)
    |> validate_length(:last_name, min: 1, max: 150)
    |> validate_length(:board_bio, max: 3000)
    |> validate_required([:first_name, :last_name])
    |> validate_phone_optional(opts)
    |> validate_date_of_birth()
    |> clear_board_bio_when_no_board_position()
  end

  @doc """
  A changeset for updating user and address information together.

  This is the admin profile form, so it accepts `:email` without the member
  verification code. A changed email is normalized and checked for format and
  uniqueness; an untouched one is left as stored, so legacy rows still save.

  Accepts the same `:validate_email` option as `email_changeset/3`.
  """
  def update_user_with_address_changeset(user, attrs, opts \\ []) do
    billing_attrs =
      (attrs["billing_address"] || attrs[:billing_address] || %{})
      |> Map.new(fn {k, v} -> {to_string(k), v} end)

    billing_empty? =
      Enum.all?(
        ["address", "city", "region", "postal_code", "country"],
        fn key ->
          (billing_attrs[key] || "") == ""
        end
      )

    user
    |> cast(attrs, [
      :email,
      :state,
      :role,
      :first_name,
      :last_name,
      :phone_number,
      :most_connected_country,
      :board_position,
      :board_bio,
      :stripe_id,
      :quickbooks_customer_id,
      :lifetime_membership_awarded_at,
      :date_of_birth
    ])
    |> then(fn changeset ->
      if billing_empty? do
        changeset
      else
        cast_assoc(changeset, :billing_address,
          with: &Address.optional_changeset/2
        )
      end
    end)
    |> validate_length(:first_name, min: 1, max: 150)
    |> validate_length(:last_name, min: 1, max: 150)
    |> validate_length(:board_bio, max: 3000)
    |> validate_required([:first_name, :last_name])
    |> validate_changed_email(opts)
    |> validate_phone_optional(opts)
    |> validate_date_of_birth()
    |> clear_board_bio_when_no_board_position()
  end

  # A blank field casts to a `nil` change, which `validate_email/2` rejects.
  defp validate_changed_email(changeset, opts) do
    if Map.has_key?(changeset.changes, :email) do
      validate_email(changeset, opts)
    else
      changeset
    end
  end

  def update_user_state_changeset(user, attrs, _opts \\ []) do
    user |> cast(attrs, [:state])
  end

  @doc """
  A minimal changeset used when approving a membership application.

  Only casts `:state` and `:date_of_birth` so that missing or incomplete
  profile fields (first_name, last_name, phone_number, etc.) never block
  an admin from approving an application.
  """
  def approve_user_changeset(user, attrs) do
    user
    |> cast(attrs, [
      :state,
      :date_of_birth,
      :primary_user_id,
      :family_relationship
    ])
    |> validate_date_of_birth()
  end

  @doc """
  A changeset that only sets a required, plausible `:date_of_birth`.
  """
  def date_of_birth_changeset(user, attrs) do
    user
    |> cast(attrs, [:date_of_birth])
    |> validate_required([:date_of_birth])
    |> validate_date_of_birth()
  end

  @doc """
  A user changeset for updating profile information.
  """
  def profile_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [
      :first_name,
      :last_name,
      :phone_number,
      :most_connected_country,
      :date_of_birth
    ])
    |> validate_length(:first_name, min: 1, max: 150)
    |> validate_length(:last_name, min: 1, max: 150)
    |> validate_required([:first_name, :last_name])
    |> validate_phone(opts)
    |> validate_date_of_birth()
  end

  @doc """
  A user changeset for updating notification preferences.
  """
  def notification_preferences_changeset(user, attrs) do
    user
    |> cast(attrs, [
      :newsletter_notifications,
      :event_notifications,
      :account_notifications,
      :account_notifications_sms,
      :event_notifications_sms
    ])
    |> validate_required([:account_notifications])
    |> validate_inclusion(:account_notifications, [true],
      message: "Account notifications cannot be disabled"
    )
  end

  defp validate_phone(changeset, _opts) do
    changeset
    |> validate_required([:phone_number])
    |> validate_length(:phone_number, max: 25)
    |> validate_maybe_accept_phone()
  end

  defp validate_phone_optional(changeset, _opts) do
    changeset
    |> validate_length(:phone_number, max: 25)
    |> validate_maybe_accept_phone_optional()
  end

  defp validate_maybe_accept_phone(changeset) do
    phone_number = get_change(changeset, :phone_number)

    if is_nil(phone_number) do
      changeset
    else
      with {:ok, phone_number} <- PhoneNumber.parse_phone_number(phone_number),
           true <- PhoneNumber.possible_phone_number?(phone_number),
           true <- PhoneNumber.valid_phone_number?(phone_number) do
        phone_number = PhoneNumber.format_phone_number(phone_number, :e164)

        changeset
        |> put_change(:phone_number, phone_number)
        |> reset_phone_verification_if_number_changed()
      else
        {:error, message} ->
          add_error(changeset, :phone_number, message)

        _ ->
          add_error(
            changeset,
            :phone_number,
            "Sorry, that does not look like a valid phone number"
          )
      end
    end
  end

  defp validate_maybe_accept_phone_optional(changeset) do
    phone_number = get_change(changeset, :phone_number)

    if is_nil(phone_number) || phone_number == "" do
      changeset
    else
      with {:ok, phone_number} <- PhoneNumber.parse_phone_number(phone_number),
           true <- PhoneNumber.possible_phone_number?(phone_number),
           true <- PhoneNumber.valid_phone_number?(phone_number) do
        phone_number = PhoneNumber.format_phone_number(phone_number, :e164)

        changeset
        |> put_change(:phone_number, phone_number)
        |> reset_phone_verification_if_number_changed()
      else
        {:error, message} ->
          add_error(changeset, :phone_number, message)

        _ ->
          add_error(
            changeset,
            :phone_number,
            "Sorry, that does not look like a valid phone number"
          )
      end
    end
  end

  # A verified stamp only vouches for the number it was set on. If the
  # normalized number differs from what's persisted, the new number hasn't
  # been verified yet, so any stale timestamp from a prior number must not
  # carry over.
  defp reset_phone_verification_if_number_changed(changeset) do
    new_number = get_change(changeset, :phone_number)
    original_number = changeset.data.phone_number

    if new_number && new_number != original_number do
      put_change(changeset, :phone_verified_at, nil)
    else
      changeset
    end
  end

  defp set_sms_notifications_from_opt_in(changeset, attrs) do
    sms_opt_in = attrs["sms_opt_in"] == "true" || attrs[:sms_opt_in] == true

    if sms_opt_in do
      changeset
      |> put_change(:account_notifications_sms, true)
      |> put_change(:event_notifications_sms, true)
    else
      changeset
      |> put_change(:account_notifications_sms, false)
      |> put_change(:event_notifications_sms, false)
    end
  end

  defp set_password_set_at_if_password_provided(changeset, opts) do
    hash_password? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    # Also check if hashed_password was set (password was already hashed in a previous step)
    hashed_password = get_change(changeset, :hashed_password)

    if hash_password? && (password || hashed_password) do
      # Only set password_set_at if it's not already set
      if get_field(changeset, :password_set_at) do
        changeset
      else
        now = DateTime.utc_now() |> DateTime.truncate(:second)
        put_change(changeset, :password_set_at, now)
      end
    else
      changeset
    end
  end

  defp validate_email(changeset, opts) do
    changeset
    |> normalize_email()
    |> validate_required([:email])
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> validate_length(:email, max: 160)
    |> maybe_validate_unique_email(opts)
  end

  defp normalize_email(changeset) do
    case get_change(changeset, :email) do
      nil -> changeset
      email -> put_change(changeset, :email, Email.normalize(email))
    end
  end

  defp validate_password(changeset, opts) do
    changeset
    |> validate_required([:password])
    |> validate_length(:password, min: 12, max: 72)
    # Examples of additional password validation:
    # |> validate_format(:password, ~r/[a-z]/, message: "at least one lower case character")
    # |> validate_format(:password, ~r/[A-Z]/, message: "at least one upper case character")
    # |> validate_format(:password, ~r/[!?@#$%^&*_0-9]/, message: "at least one digit or punctuation character")
    |> maybe_hash_password(opts)
  end

  defp validate_password_optional(changeset, opts, require_password) do
    if require_password do
      validate_password(changeset, opts)
    else
      changeset
      |> validate_length(:password, min: 12, max: 72)
      |> maybe_hash_password(opts)
    end
  end

  defp maybe_hash_password(changeset, opts) do
    hash_password? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    if hash_password? && password && changeset.valid? do
      changeset
      # If using Argon, then further validate it is at most 72 bytes long
      |> validate_length(:password, max: 72, count: :bytes)
      # Hashing could be done with `Ecto.Changeset.prepare_changes/2`, but that
      # would keep the database transaction open longer and hurt performance.
      |> put_change(:hashed_password, Argon2.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  defp maybe_validate_unique_email(changeset, opts) do
    if Keyword.get(opts, :validate_email, true) do
      changeset
      |> reject_canonical_email_collision()
      |> unsafe_validate_unique(:email, Ysc.Repo)
      |> unique_constraint(:email)
    else
      changeset
    end
  end

  # unsafe_validate_unique/3 only compares the stored email column. Login and
  # OAuth look up Gmail addresses by canonical form (dots and plus-tags stripped),
  # so a legacy row stored as jane.doe@gmail.com would not collide with a new
  # janedoe@gmail.com signup — and get_user_by_email/1 would then prefer the
  # new canonical row, locking the original member out.
  defp reject_canonical_email_collision(changeset) do
    email = get_field(changeset, :email)
    current_id = changeset.data.id

    if is_binary(email) and email != "" do
      case get_by_canonical_email(email) do
        %User{id: id} when id != current_id ->
          add_error(changeset, :email, "has already been taken")

        _ ->
          changeset
      end
    else
      changeset
    end
  end

  @doc """
  Finds a user by email using the same canonical Gmail matching as login.

  Exact column match is tried first (normalized address). If that misses,
  Gmail/Googlemail aliases stored with dots or plus-tags are considered.
  """
  def get_by_canonical_email(email) when is_binary(email) do
    normalized_email = Email.normalize(email)

    case Ysc.Repo.get_by(User, email: normalized_email) do
      %User{} = user ->
        user

      nil ->
        find_by_gmail_alias(normalized_email)
    end
  end

  @doc """
  The user id for a canonical mailbox, or nil.

  Exact column match first (normalized address), then the same Gmail/Googlemail
  alias fallback as `get_by_canonical_email/1`. Selects only `id`.
  """
  def get_id_by_canonical_email(email) when is_binary(email) do
    normalized_email = Email.normalize(email)

    case Ysc.Repo.one(exact_email_id_query(normalized_email)) do
      id when is_binary(id) ->
        id

      nil ->
        find_id_by_gmail_alias(normalized_email)
    end
  end

  # Pushes Gmail canonicalization into Postgres so login/signup collision
  # checks are a single indexed equality, not a Seq Scan of every
  # `@gmail.com` / `@googlemail.com` row loaded into Elixir.
  #
  # Must stay in sync with `users_gmail_canonical_email_index`
  # (priv/repo/migrations/20260822120000_unify_gmail_googlemail_canonical_index.exs)
  # and with `Ysc.Accounts.Email.normalize/1` (strip dots, then plus-tags,
  # map googlemail.com → gmail.com).
  defp find_by_gmail_alias(normalized_email) do
    if Email.gmail?(normalized_email) do
      gmail_alias_query(normalized_email)
      |> Ysc.Repo.one()
    end
  end

  defp find_id_by_gmail_alias(normalized_email) do
    if Email.gmail?(normalized_email) do
      Ysc.Repo.one(gmail_alias_id_query(normalized_email))
    end
  end

  defp exact_email_id_query(email) when is_binary(email) do
    from(u in User, where: u.email == ^email, select: u.id)
  end

  defp gmail_alias_id_query(normalized_email)
       when is_binary(normalized_email) do
    from(u in gmail_alias_query(normalized_email), select: u.id)
  end

  defp gmail_alias_query(normalized_email) when is_binary(normalized_email) do
    from(u in User,
      where:
        fragment(
          """
          split_part(
            regexp_replace(split_part(lower((?)::text), '@', 1), '[.]', '', 'g'),
            '+',
            1
          ) || '@' ||
          case
            when split_part(lower((?)::text), '@', 2) = 'googlemail.com'
              then 'gmail.com'
            else split_part(lower((?)::text), '@', 2)
          end
          """,
          u.email,
          u.email,
          u.email
        ) == ^normalized_email,
      limit: 1
    )
  end

  @doc false
  def ci_query_explain_gmail_alias_query do
    gmail_alias_query("ciqueryexplain@gmail.com")
  end

  @doc false
  def ci_query_explain_user_id_by_email_query do
    exact_email_id_query("ciqueryexplain@example.com")
  end

  @doc false
  def ci_query_explain_user_id_by_gmail_alias_query do
    gmail_alias_id_query("ciqueryexplain@gmail.com")
  end

  @doc """
  A user changeset for changing the email.

  It requires the email to change otherwise an error is added.
  """
  def email_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email])
    |> validate_email(opts)
    |> case do
      %{changes: %{email: _}} = changeset -> changeset
      %{} = changeset -> add_error(changeset, :email, "did not change")
    end
  end

  @doc """
  A user changeset for changing the password.

  ## Options

    * `:hash_password` - Hashes the password so it can be stored securely
      in the database and ensures the password field is cleared to prevent
      leaks in the logs. If password hashing is not needed and clearing the
      password field is not desired (like when using this changeset for
      validations on a LiveView form), this option can be set to `false`.
      Defaults to `true`.
  """
  def password_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:password])
    |> validate_confirmation(:password,
      message:
        "Passwords don't match. Please enter the same password in both fields."
    )
    |> validate_password(opts)
  end

  @doc """
  Confirms the account by setting `confirmed_at`.
  """
  def confirm_changeset(user) do
    now = Timex.now() |> DateTime.truncate(:second)
    change(user, confirmed_at: now)
  end

  @doc """
  Verifies the password.

  If there is no user or the user doesn't have a password, we call
  `Argon2.no_user_verify/0` to avoid timing attacks.
  """
  def valid_password?(
        %Ysc.Accounts.User{hashed_password: hashed_password},
        password
      )
      when is_binary(hashed_password) and byte_size(password) > 0 do
    Argon2.verify_pass(password, hashed_password)
  end

  def valid_password?(_, _) do
    Argon2.no_user_verify()
    false
  end

  @doc """
  Validates the current password otherwise adds an error to the changeset.
  """
  def validate_current_password(changeset, password) do
    if valid_password?(changeset.data, password) do
      changeset
    else
      add_error(changeset, :current_password, "is not valid")
    end
  end

  @doc """
  Changeset for marking email as verified.
  """
  def email_verification_changeset(user, attrs) do
    user
    |> cast(attrs, [:email_verified_at])
    |> validate_required([:email_verified_at])
  end

  @doc """
  Changeset for marking phone as verified.
  """
  def phone_verification_changeset(user, attrs) do
    user
    |> cast(attrs, [
      :phone_verified_at,
      :account_notifications_sms,
      :event_notifications_sms
    ])
    |> validate_required([:phone_verified_at])
  end

  @doc """
  Changeset for marking password as set.
  """
  def password_set_changeset(user, attrs) do
    user
    |> cast(attrs, [:password_set_at])
    |> validate_required([:password_set_at])
  end

  defp clear_board_bio_when_no_board_position(changeset) do
    if is_nil(get_field(changeset, :board_position)) do
      put_change(changeset, :board_bio, nil)
    else
      changeset
    end
  end

  defp copy_date_of_birth_from_application(changeset) do
    # If date_of_birth is not directly set, try to get it from the nested registration_form
    case get_change(changeset, :date_of_birth) do
      nil ->
        # Try to get birth_date from the nested registration_form changeset
        registration_form_changeset = get_change(changeset, :registration_form)

        case registration_form_changeset do
          %Ecto.Changeset{changes: %{birth_date: birth_date}}
          when not is_nil(birth_date) ->
            put_change(changeset, :date_of_birth, birth_date)

          %Ecto.Changeset{data: %{birth_date: birth_date}}
          when not is_nil(birth_date) ->
            put_change(changeset, :date_of_birth, birth_date)

          _ ->
            changeset
        end

      _ ->
        changeset
    end
  end

  defp validate_date_of_birth(changeset) do
    date_of_birth =
      get_change(changeset, :date_of_birth) ||
        get_field(changeset, :date_of_birth)

    cond do
      is_nil(date_of_birth) ->
        changeset

      Date.compare(date_of_birth, ~D[1900-01-01]) == :lt ->
        add_error(changeset, :date_of_birth, "must be after 1900")

      Date.compare(date_of_birth, Date.utc_today()) == :gt ->
        add_error(changeset, :date_of_birth, "cannot be in the future")

      true ->
        changeset
    end
  end

  @doc """
  Returns the provider_id of the default payment method.
  """
  def payment_id(%__MODULE__{} = user) do
    case Ysc.Payments.get_default_payment_method(user) do
      %{provider_id: provider_id} -> provider_id
      nil -> nil
    end
  end

  @doc """
  Populates virtual fields on a user struct.
  This should be called after preloading associations.
  """
  def populate_virtual_fields(%__MODULE__{} = user) do
    user
    |> Map.put(:payment_id, payment_id(user))
  end
end
