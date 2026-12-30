using ThermoKeto.Web.Services;

namespace ThermoKeto.Web.Models;

public sealed record RecipeEditorResult(
    Recipe Recipe,
    PendingUserPhoto? NewPhoto,
    bool RemoveCustomPhoto);
