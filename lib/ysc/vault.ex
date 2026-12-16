defmodule Ysc.Vault do
  @moduledoc """
  Encryption vault for the YSC application using Cloak.

  Configures AES-256-GCM encryption for sensitive data. The encryption key
  is read from the CLOAK_ENCRYPTION_KEY environment variable.

  Only dev and test builds fall back to a built-in key so local development
  works without setup. Any other build (production, sandbox) raises on start
  when the variable is missing or empty, instead of quietly encrypting bank
  details and tokens with a key that is written in the source. The build, not
  runtime config, decides this (`Mix.env/0` at compile time), because the
  `:environment` setting defaults to "dev" when `ENVIRONMENT` is unset.
  """
  use Cloak.Vault, otp_app: :ysc

  @allow_dev_key? Mix.env() in [:dev, :test]

  # Development-only key (32 bytes = 256 bits for AES-256-GCM). Never used in
  # a build that is not dev or test.
  @dev_key "bM0gnyyHEn6fJkQQvqrJRRSC9Cfp/bLrmZ9S3dUKL1k="

  @impl GenServer
  def init(config) do
    config =
      Keyword.put(config, :ciphers,
        default: {
          Cloak.Ciphers.AES.GCM,
          tag: "AES.GCM.V1", key: decode_env!("CLOAK_ENCRYPTION_KEY")
        }
      )

    {:ok, config}
  end

  defp decode_env!(var) do
    encryption_key(System.get_env(var), var, @allow_dev_key?)
  end

  @doc false
  # Pure so the fail-closed rule can be tested without rebuilding the app.
  def encryption_key(value, var, allow_dev_key?)

  def encryption_key(value, var, allow_dev_key?) when value in [nil, ""] do
    if allow_dev_key? do
      Base.decode64!(@dev_key)
    else
      raise """
      environment variable #{var} is missing.
      It is the AES-256-GCM key for encrypted fields (bank accounts, tokens),
      and this build has no development fallback.
      Generate one with: :crypto.strong_rand_bytes(32) |> Base.encode64()
      """
    end
  end

  def encryption_key(value, var, _allow_dev_key?) do
    decoded = Base.decode64!(value)

    # Validate key size for AES-256-GCM (must be 32 bytes)
    if byte_size(decoded) != 32 do
      raise """
      Invalid #{var}: key must be 32 bytes (256 bits) for AES-256-GCM.
      Generate a valid key with: :crypto.strong_rand_bytes(32) |> Base.encode64()
      Current key size: #{byte_size(decoded)} bytes
      """
    end

    decoded
  end
end
