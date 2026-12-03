-- Copy to ~/.config/rex/rex-fm-title/config.lua. Every setting is optional.
-- Options passed to setup() in Rex's init.lua win over these.
return {
  -- "slug" names a session like "login-crash-fix" (default),
  -- "title" like "Login Crash Fix".
  mode = "slug",

  -- Seconds between passes over the sessions. Floor: 5. Default: 30.
  poll_interval = 30,
}
