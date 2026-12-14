defmodule Multitenancy.Plug.Dispatch do
  @moduledoc """
  Hands the request over to the current theme's router, or to the
  `:platform` router when no site was resolved or the path is one of the
  `:platform_paths`. Replaces the `plug MyAppWeb.Router` line at the end of
  the endpoint.

      plug Multitenancy.Plug.Dispatch, platform: MyAppWeb.Router

  ## Theme error pages

  By default an exception raised while a theme serves the request is rendered
  by the endpoint's `:render_errors` view, outside the site's layout. List the
  statuses the themes render themselves in `:error_pages`:

      plug Multitenancy.Plug.Dispatch,
        platform: MyAppWeb.Router,
        error_pages: [404, 500]

  When the theme raises with one of those statuses (no route, a missing
  record, a crash), the request is dispatched again to the theme's router at
  `/<status>` (`/404`, `/500`), the counterpart of Rails'
  `config.exceptions_app`. Each theme router needs that route:

      match :*, "/404", MyTheme.ErrorController, :show

  As in the endpoint, a missing route is answered without raising; any other
  exception is re-raised once the page is sent, so it is still logged and
  reported, and the endpoint renders nothing more. Platform requests, other
  statuses, a theme error page that raises itself and endpoints with
  `debug_errors: true` keep the endpoint's rendering.
  """

  @behaviour Plug

  @already_sent {:plug_conn, :sent}

  @impl true
  def init(opts) do
    %{
      platform: Keyword.fetch!(opts, :platform),
      platform_paths: Keyword.get(opts, :platform_paths),
      error_pages: Keyword.get(opts, :error_pages, [])
    }
  end

  @impl true
  def call(conn, opts) do
    case router(conn, opts) do
      {:theme, router} when opts.error_pages != [] -> route_with_error_pages(conn, router, opts.error_pages)
      {_kind, router} -> route(conn, router)
    end
  end

  defp router(conn, %{platform: platform, platform_paths: platform_paths}) do
    case conn.private do
      %{multitenancy_site: site} ->
        if Multitenancy.platform_path?(conn.path_info, platform_paths || Multitenancy.platform_paths()),
          do: {:platform, platform},
          else: {:theme, site.theme.router}

      _ ->
        {:platform, platform}
    end
  end

  defp route(conn, router), do: router.call(conn, router.init([]))

  defp route_with_error_pages(conn, router, error_pages) do
    route(conn, router)
  catch
    kind, reason ->
      stack = __STACKTRACE__
      status = status(kind, reason, stack)

      rendered =
        if status in error_pages and not debug_errors?(conn) and not already_sent?(),
          do: render_error_page(conn, router, status)

      case {rendered, reason} do
        {%Plug.Conn{} = conn, %Phoenix.Router.NoRouteError{}} -> conn
        _other -> :erlang.raise(kind, reason, stack)
      end
  end

  defp render_error_page(conn, router, status) do
    route(%{conn | path_info: [Integer.to_string(status)]}, router)
  catch
    _kind, _reason -> nil
  end

  defp status(_kind, %Plug.Conn.WrapperError{kind: kind, reason: reason, stack: stack}, _stack),
    do: status(kind, reason, stack)

  defp status(:error, reason, stack), do: :error |> Exception.normalize(reason, stack) |> Plug.Exception.status()
  defp status(_kind, _reason, _stack), do: 500

  defp debug_errors?(conn) do
    case conn.private do
      %{phoenix_endpoint: endpoint} -> endpoint.config(:debug_errors, false) == true
      _ -> false
    end
  end

  defp already_sent? do
    receive do
      @already_sent ->
        send(self(), @already_sent)
        true
    after
      0 -> false
    end
  end
end
