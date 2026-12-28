defmodule Ysc.Logging do
  @moduledoc """
  Custom logging module that automatically sends errors to Sentry.

  This module wraps Elixir's Logger and automatically captures exceptions
  and errors to Sentry when logging at the error level.

  ## Test Environment

  In test environment (compile-time check):
  - Logs are still emitted to Logger (so tests can capture them)
  - Sentry integration code is not compiled (no external calls during tests)

  ## Usage

      # Basic error logging (automatically sent to Sentry in prod)
      Ysc.Logging.error("Failed to process payment", user_id: user.id)

      # With exception and stacktrace
      rescue
        error ->
          Ysc.Logging.error("Payment processing failed",
            error: error,
            stacktrace: __STACKTRACE__,
            extra: %{payment_id: payment.id},
            tags: %{service: "stripe"}
          )
      end

      # Other log levels work normally (not sent to Sentry)
      Ysc.Logging.info("User logged in", user_id: user.id)
      Ysc.Logging.warning("Rate limit approaching", current: 90, max: 100)
  """

  # Compile-time check for test environment
  @in_test Mix.env() == :test

  # `:extra` keys sent to Sentry for calls without an `:error`, on top of any
  # `*_id` key. Identifiers and enum-ish codes only: `inspect(reason)`, messages,
  # queries and response bodies can hold credentials or personal data.
  @safe_extra_keys ~w(
    debit_credit endpoint event_type expected expense_report_status fault_type
    format kind method paid paid_cents path status status_code step type
  )a
  @max_extra_length 200

  @doc """
  Runs `fun` with `error/2` downgraded to a warning (no Sentry report).

  For best-effort background work, such as syncing Google Photos albums, whose
  failures must never page anyone. The flag is per process and restored after.
  """
  def quiet(fun) when is_function(fun, 0) do
    previous = Process.put(:ysc_logging_quiet, true)

    try do
      fun.()
    after
      if previous,
        do: Process.put(:ysc_logging_quiet, previous),
        else: Process.delete(:ysc_logging_quiet)
    end
  end

  @doc false
  def quiet?, do: Process.get(:ysc_logging_quiet, false)

  @doc false
  def normalize_opts(opts) do
    if is_map(opts), do: Enum.to_list(opts), else: opts
  end

  @doc false
  def maybe_put_sentry_opt(opts, _key, nil), do: opts
  def maybe_put_sentry_opt(opts, key, value), do: Keyword.put(opts, key, value)

  @doc false
  def maybe_merge_extra(base, nil), do: base

  def maybe_merge_extra(base, extra) when is_map(extra),
    do: Map.merge(base, extra)

  @doc false
  def build_error_metadata(opts, nil, _stacktrace), do: opts

  def build_error_metadata(opts, error, stacktrace) do
    error_message =
      if is_exception(error) do
        Exception.message(error)
      else
        inspect(error)
      end

    base = Keyword.put(opts, :error, error_message)

    if stacktrace do
      Keyword.put(base, :stacktrace, format_stacktrace(stacktrace))
    else
      base
    end
  end

  @doc false
  # Calls without an `:error` reach Sentry only through `Sentry.LoggerHandler`,
  # which reads extra and tags from the `:sentry` metadata. With an `:error`,
  # `capture_sentry/6` sends them instead.
  def put_sentry_metadata(metadata, nil, extra, tags)
      when is_map(extra) or is_map(tags) do
    Keyword.put(metadata, :sentry,
      extra: safe_extra(extra || %{}),
      tags: tags || %{}
    )
  end

  def put_sentry_metadata(metadata, _error, _extra, _tags), do: metadata

  defp safe_extra(extra) do
    {safe, omitted} =
      Enum.split_with(extra, fn {key, value} ->
        safe_extra_key?(key) and safe_extra_value?(value)
      end)

    safe = Map.new(safe)

    # Name what was left out, so whoever reads the event knows to look further.
    if omitted == [],
      do: safe,
      else: Map.put(safe, :omitted_extra, Enum.map(omitted, &elem(&1, 0)))
  end

  defp safe_extra_key?(key) when is_atom(key),
    do: key in @safe_extra_keys or String.ends_with?(to_string(key), "_id")

  defp safe_extra_key?(_key), do: false

  defp safe_extra_value?(value) when is_binary(value),
    do: String.length(value) <= @max_extra_length

  defp safe_extra_value?(value), do: is_atom(value) or is_number(value)

  defp format_stacktrace(stacktrace) when is_binary(stacktrace), do: stacktrace

  defp format_stacktrace(stacktrace),
    do: Exception.format_stacktrace(stacktrace)

  @doc false
  def capture_sentry(
        nil,
        _stacktrace,
        _sentry_extra,
        _sentry_tags,
        _message,
        _opts
      ),
      do: :ok

  def capture_sentry(
        error,
        stacktrace,
        sentry_extra,
        sentry_tags,
        message,
        opts
      ) do
    sentry_opts = []

    sentry_opts =
      maybe_put_sentry_opt(
        sentry_opts,
        :stacktrace,
        sentry_stacktrace(stacktrace)
      )

    base_extra = %{log_message: message, metadata: Enum.into(opts, %{})}
    final_extra = maybe_merge_extra(base_extra, sentry_extra)
    sentry_opts = Keyword.put(sentry_opts, :extra, final_extra)
    sentry_opts = maybe_put_sentry_opt(sentry_opts, :tags, sentry_tags)

    if is_exception(error) do
      Sentry.capture_exception(error, sentry_opts)
    else
      Sentry.capture_message(
        "Error: #{message}",
        Keyword.merge(sentry_opts, level: :error)
      )
    end
  end

  # Sentry expects a raw stacktrace list; callers sometimes pass a formatted string.
  defp sentry_stacktrace(stacktrace) when is_list(stacktrace), do: stacktrace
  defp sentry_stacktrace(_), do: nil

  @doc """
  Log an error message and automatically send to Sentry if error/exception is present.

  ## Options

  - `:error` - An exception struct to capture in Sentry
  - `:stacktrace` - Stacktrace to attach (usually `__STACKTRACE__`)
  - `:extra` - Additional context as a map for Sentry. Without an `:error`, only
    `*_id` keys and a short allowlist of codes are sent; other keys are listed by
    name under `:omitted_extra`
  - `:tags` - Tags to categorize the error in Sentry
  - All other keyword options are passed to Logger.error as metadata

  ## Examples

      # Simple error log
      Ysc.Logging.error("Something went wrong", user_id: 123)

      # With exception
      rescue
        _error ->
          Ysc.Logging.error("Failed to save",
            error: error,
            stacktrace: __STACKTRACE__,
            entity_id: entity.id
          )
      end

      # With Sentry extras and tags
      Ysc.Logging.error("API call failed",
        error: error,
        stacktrace: __STACKTRACE__,
        extra: %{endpoint: "/api/users", status: 500},
        tags: %{service: "external_api", environment: "production"}
      )
  """
  defmacro error(message, opts \\ []) do
    quote do
      require Logger

      opts = Ysc.Logging.normalize_opts(unquote(opts))
      message = unquote(message)

      {error, opts} = Keyword.pop(opts, :error)
      {stacktrace, opts} = Keyword.pop(opts, :stacktrace)
      {sentry_extra, opts} = Keyword.pop(opts, :extra)
      {sentry_tags, opts} = Keyword.pop(opts, :tags)

      logger_metadata =
        opts
        |> Ysc.Logging.build_error_metadata(error, stacktrace)
        |> Ysc.Logging.put_sentry_metadata(error, sentry_extra, sentry_tags)

      if Ysc.Logging.quiet?() do
        Logger.warning(message, logger_metadata)
      else
        Logger.error(message, logger_metadata)
        unquote(capture_call())
      end

      :ok
    end
  end

  # Not compiled in test, so tests never call Sentry.
  if @in_test do
    defp capture_call, do: nil
  else
    defp capture_call do
      quote do
        Ysc.Logging.capture_sentry(
          error,
          stacktrace,
          sentry_extra,
          sentry_tags,
          message,
          opts
        )
      end
    end
  end

  @doc """
  Log an info message (no Sentry capture).
  """
  defmacro info(message, opts \\ []) do
    quote do
      require Logger
      Logger.info(unquote(message), Ysc.Logging.normalize_opts(unquote(opts)))
    end
  end

  @doc """
  Log a warning message (no Sentry capture).
  """
  defmacro warning(message, opts \\ []) do
    quote do
      require Logger

      Logger.warning(
        unquote(message),
        Ysc.Logging.normalize_opts(unquote(opts))
      )
    end
  end

  @doc """
  Sets the log level for an OTP application (passthrough to `Logger.put_application_level/2`).
  """
  def put_application_level(app, level) do
    Logger.put_application_level(app, level)
  end

  @doc """
  Log a debug message (no Sentry capture).
  """
  defmacro debug(message, opts \\ []) do
    quote do
      require Logger
      Logger.debug(unquote(message), Ysc.Logging.normalize_opts(unquote(opts)))
    end
  end
end
