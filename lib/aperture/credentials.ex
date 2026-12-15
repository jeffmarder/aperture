defmodule Aperture.Credentials do
  @moduledoc """
  The credential the broker signs in with, where a map has a `login`. It comes from the broker's
  environment (`APERTURE_LOGIN_USERNAME`, `APERTURE_LOGIN_PASSWORD`) and is kept nowhere else. It
  goes to the driver for the sign-in and to nobody else: not the agent, the audit log or any log.
  """

  @doc "{:ok, %{username: ..., password: ...}} or :none."
  def fetch do
    case Application.get_env(:aperture, :credentials) do
      %{username: u, password: p} when is_binary(u) and is_binary(p) ->
        {:ok, %{username: u, password: p}}

      nil ->
        with u when is_binary(u) and u != "" <- System.get_env("APERTURE_LOGIN_USERNAME"),
             p when is_binary(p) and p != "" <- System.get_env("APERTURE_LOGIN_PASSWORD") do
          {:ok, %{username: u, password: p}}
        else
          _ -> :none
        end
    end
  end
end
