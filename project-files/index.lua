local App = require("domain.hw_app")

function on_load(ctx) App.start(ctx) end
function on_input(ctx, ev) return App.input(ctx, ev) end
function on_draw(ctx, g) App.draw(ctx, g) end
function on_leave(ctx) App.leave(ctx) end
