-- Forge OS: leave a portal's screen-share connection as the portal made it.
-- See 50-forge-screen-share.conf. Camera connections carry the role "Camera"
-- and are WirePlumber's to decide, as before.

SimpleEventHook {
  name = "client/forge-keep-portal-access",
  after = "client/find-default-access",
  before = "client/apply-access",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-access" },
    },
  },
  execute = function (event)
    local client = event:get_subject ()
    if client:get_property ("pipewire.access") == "portal"
        and (client:get_property ("pipewire.access.portal.media_roles") or "") == "" then
      event:set_data ("permission-manager", nil)
    end
  end
}:register()
