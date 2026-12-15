defmodule WorkpaneWeb.Icons do
  @moduledoc false
  use Phoenix.Component

  attr :name, :string, required: true
  attr :class, :string, default: "icon"

  def icon(%{name: "logo"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 24 24" fill="none" aria-hidden="true">
      <rect x="2.5" y="3.5" width="19" height="17" rx="3.5" stroke="currentColor" stroke-width="1.8" />
      <path d="M9 3.5V20.5" stroke="currentColor" stroke-width="1.8" />
      <path
        d="M13 9.5L15.5 12L13 14.5"
        stroke="currentColor"
        stroke-width="1.8"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
      <path
        d="M5.5 8H6.5M5.5 12H6.5M5.5 16H6.5"
        stroke="currentColor"
        stroke-width="1.8"
        stroke-linecap="round"
      />
    </svg>
    """
  end

  def icon(%{name: "branch"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <circle cx="4.5" cy="3.5" r="1.75" stroke="currentColor" stroke-width="1.4" />
      <circle cx="11.5" cy="5.5" r="1.75" stroke="currentColor" stroke-width="1.4" />
      <circle cx="4.5" cy="12.5" r="1.75" stroke="currentColor" stroke-width="1.4" />
      <path
        d="M4.5 5.25V10.75M11.5 7.25C11.5 9.5 9.5 10.5 6.25 10.5H4.5"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
      />
    </svg>
    """
  end

  def icon(%{name: "folder"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M2 4.25C2 3.56 2.56 3 3.25 3H6.1c.36 0 .7.16.94.43l.72.82c.24.27.58.42.94.42h4.05c.69 0 1.25.56 1.25 1.25v5.83c0 .69-.56 1.25-1.25 1.25h-9.5C2.56 13 2 12.44 2 11.75V4.25Z"
        stroke="currentColor"
        stroke-width="1.35"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "file"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M4 2.5h5.2L12.5 5.8V13.5H4V2.5Z"
        stroke="currentColor"
        stroke-width="1.35"
        stroke-linejoin="round"
      />
      <path d="M9 2.5V6h3.5" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round" />
    </svg>
    """
  end

  def icon(%{name: "server"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <rect x="2" y="2.5" width="12" height="4.5" rx="1.2" stroke="currentColor" stroke-width="1.35" />
      <rect x="2" y="9" width="12" height="4.5" rx="1.2" stroke="currentColor" stroke-width="1.35" />
      <circle cx="4.5" cy="4.75" r=".75" fill="currentColor" />
      <circle cx="4.5" cy="11.25" r=".75" fill="currentColor" />
    </svg>
    """
  end

  def icon(%{name: "refresh"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M13 8a5 5 0 1 1-1.46-3.54L13 6"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
      <path
        d="M13 2.75V6H9.75"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "search"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <circle cx="7.25" cy="7.25" r="4.25" stroke="currentColor" stroke-width="1.4" />
      <path
        d="M10.5 10.5L13.75 13.75"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
      />
    </svg>
    """
  end

  def icon(%{name: "plus"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M8 3.25v9.5M3.25 8h9.5"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linecap="round"
      />
    </svg>
    """
  end

  def icon(%{name: "settings"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <circle cx="8" cy="8" r="2.25" stroke="currentColor" stroke-width="1.35" />
      <path
        d="M8 2.25v1.3M8 12.45v1.3M2.25 8h1.3M12.45 8h1.3M3.93 3.93l.92.92M11.15 11.15l.92.92M12.07 3.93l-.92.92M4.85 11.15l-.92.92"
        stroke="currentColor"
        stroke-width="1.35"
        stroke-linecap="round"
      />
    </svg>
    """
  end

  def icon(%{name: "history"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M3 8a5 5 0 1 0 1.46-3.54L3 6"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
      <path
        d="M3 2.75V6h3.25M8 5.25V8l2 1.25"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "sun"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <circle cx="8" cy="8" r="2.75" stroke="currentColor" stroke-width="1.4" />
      <path
        d="M8 2v1.25M8 12.75V14M2 8h1.25M12.75 8H14M3.76 3.76l.88.88M11.36 11.36l.88.88M12.24 3.76l-.88.88M4.64 11.36l-.88.88"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
      />
    </svg>
    """
  end

  def icon(%{name: "moon"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M12.8 9.85A5.25 5.25 0 0 1 6.15 3.2a5.25 5.25 0 1 0 6.65 6.65Z"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "edit"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M11.2 2.8l2 2L5.5 12.5H3.5v-2l7.7-7.7Z"
        stroke="currentColor"
        stroke-width="1.35"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "save"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M3 2.5h8.2L13.5 4.8V13.5H3V2.5Z"
        stroke="currentColor"
        stroke-width="1.35"
        stroke-linejoin="round"
      />
      <path
        d="M5.5 2.5v3.5h4.5V2.5M5.5 13.5V9.5h5v4"
        stroke="currentColor"
        stroke-width="1.35"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "up"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M8 12.5V3.5M4.25 7.25L8 3.5l3.75 3.75"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "logout"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M6.5 2.75H3.75A1.25 1.25 0 0 0 2.5 4v8a1.25 1.25 0 0 0 1.25 1.25H6.5M10.25 11.25L13.5 8l-3.25-3.25M13.5 8H6"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "lock"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <rect x="3" y="7" width="10" height="6.5" rx="1.5" stroke="currentColor" stroke-width="1.4" />
      <path
        d="M5.25 7V5a2.75 2.75 0 1 1 5.5 0v2"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
      />
    </svg>
    """
  end

  def icon(%{name: "wrap"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M2.5 4h11M2.5 8h8.25a2.25 2.25 0 0 1 0 4.5H8.5M2.5 12.5h3.25"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
      />
      <path
        d="M10 11l-1.75 1.5L10 14"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(%{name: "eye"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M1.75 8S4 4 8 4s6.25 4 6.25 4-2.25 4-6.25 4S1.75 8 1.75 8Z"
        stroke="currentColor"
        stroke-width="1.35"
        stroke-linejoin="round"
      />
      <circle cx="8" cy="8" r="1.6" stroke="currentColor" stroke-width="1.35" />
    </svg>
    """
  end

  def icon(%{name: "close"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M4.25 4.25l7.5 7.5M11.75 4.25l-7.5 7.5"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linecap="round"
      />
    </svg>
    """
  end

  def icon(%{name: "trash"} = assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <path
        d="M2.75 4.25h10.5M6 4.25V3a.75.75 0 0 1 .75-.75h2.5A.75.75 0 0 1 10 3v1.25M4.25 4.25l.6 8.35a1 1 0 0 0 1 .9h4.3a1 1 0 0 0 1-.9l.6-8.35"
        stroke="currentColor"
        stroke-width="1.35"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  def icon(assigns) do
    ~H"""
    <svg class={@class} viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <circle cx="8" cy="8" r="3" stroke="currentColor" stroke-width="1.4" />
    </svg>
    """
  end
end
