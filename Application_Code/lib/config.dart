// Default Render API URL (public endpoint, zero secrets).
// Can also be changed inside the app's Settings sheet without rebuilding.
const String kDefaultRenderBaseUrl = 'https://YOUR-RENDER-SERVICE.onrender.com';

const List<int> kRadiusOptionsMeters = [200, 1000, 2000, 3000, 5000];
const int kDefaultRadiusMeters = 3000;

// Auto-track movement thresholds (protects Render free tier & ORS 500/day quota)
const int kAutoTrackDistanceMeters = 120;
const int kAutoTrackCooldownSeconds = 25;

// Fallback coordinates used only when Manual Location is enabled in Settings
const double kDefaultManualLat = 22.439100;
const double kDefaultManualLng = 88.401200;
