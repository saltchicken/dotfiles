-- Workspace rules wiki https://wiki.hypr.land/Configuring/Basics/Workspace-Rules/
-- Add workspace rules here. Do not have duplicate workspaces.
hl.workspace_rule({ workspace = "name:gaming", monitor = PRIMARY_MONITOR, default = true })

-- Pin workspaces to specific monitors
for i = 1, 8 do
    hl.workspace_rule({ workspace = i, monitor = MONITOR1, default = true })
end
hl.workspace_rule({ workspace = 9,  monitor = MONITOR2, default = true })
hl.workspace_rule({ workspace = 10, monitor = MONITOR3, default = true })

-- Keep all 10 workspaces alive so the Noctalia bar always shows them
for i = 1, 10 do
    hl.workspace_rule({ workspace = i, persistent = true })
end

-- For other layouts such as scrolling, see example below
-- hl.workspace_rule({ workspace = "1", monitor = MONITOR1, default = true, persistent = true, layout = "scrolling" })
