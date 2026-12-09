-- Applied by the Omarchy plugin after NiriCapture loads and after every config
-- reload. Copy this file and omarchy/bindings.json into
-- ~/.config/niricapture/omarchy.lua to take full control of both.
if not (hl.plugin and hl.plugin.niricapture) then return end

-- Keep the settings people pick in the toolbar between captures.
hl.config({ plugin = { niricapture = { remember_settings = true } } })
