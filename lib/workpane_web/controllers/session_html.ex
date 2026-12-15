defmodule WorkpaneWeb.SessionHTML do
  use WorkpaneWeb, :html
  import WorkpaneWeb.Icons

  def new(assigns) do
    ~H"""
    <div class="auth-shell">
      <header class="topbar topbar-minimal">
        <span class="brand">
          <.icon name="logo" class="brand-mark" />
          <span>Workpane</span>
        </span>
        <div class="topbar-right">
          <button
            type="button"
            class="icon-btn theme-toggle"
            id="theme-toggle"
            phx-hook="ThemeToggle"
            aria-label="Toggle color theme"
            title="Toggle color theme"
          >
            <.icon name="sun" class="icon icon-sun" />
            <.icon name="moon" class="icon icon-moon" />
          </button>
        </div>
      </header>
      <main class="login-stage">
        <section class="login">
          <div class="login-header">
            <div class="login-badge">
              <.icon name="lock" class="icon" />
            </div>
            <h1>Sign in</h1>
            <p class="muted">Enter your administrator password to access Workpane.</p>
          </div>
          <p :if={@error} role="alert" class="banner banner-error">{@error}</p>
          <.form for={%{}} action={~p"/login"} method="post" class="login-form">
            <div class="field">
              <label for="password">Administrator password</label>
              <input
                id="password"
                name="password"
                type="password"
                autocomplete="current-password"
                placeholder="••••••••••••"
                maxlength="1024"
                autofocus
                required
              />
            </div>
            <button type="submit" class="btn-primary btn-block">Sign in</button>
          </.form>
        </section>
      </main>
    </div>
    """
  end
end
