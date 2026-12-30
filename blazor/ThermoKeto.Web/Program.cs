using Microsoft.AspNetCore.Components.Web;
using Microsoft.AspNetCore.Components.WebAssembly.Hosting;
using Radzen;
using ThermoKeto.Web;
using ThermoKeto.Web.Services;

var builder = WebAssemblyHostBuilder.CreateDefault(args);
builder.RootComponents.Add<App>("#app");
builder.RootComponents.Add<HeadOutlet>("head::after");

builder.Services.AddScoped(_ => new HttpClient { BaseAddress = new Uri(builder.HostEnvironment.BaseAddress) });
builder.Services.AddRadzenComponents();

// Services ThermoKeto (100 % C# pur + 2 ponts JS minimaux)
builder.Services.AddScoped<IndexedDbStore>();
builder.Services.AddScoped<IRecipeRepository, RecipeRepository>();
builder.Services.AddScoped<BrowserBridgeService>();
builder.Services.AddScoped<RecipeStateService>();
builder.Services.AddScoped<IGoogleAuthService, GoogleIdentityAuthService>();
builder.Services.AddScoped<IGoogleDriveClient, GoogleDriveClient>();
builder.Services.AddScoped<GoogleDriveSyncService>();
builder.Services.AddScoped<PhotoCacheService>();

await builder.Build().RunAsync();
