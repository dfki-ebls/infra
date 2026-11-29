{ caddy }:
caddy.withPlugins {
  plugins = [
    "github.com/porech/caddy-maxmind-geolocation@v1.0.3"
  ];
  hash = "sha256-hFJOvrMtw32scrTsW25HFxMGQ5l/FI/IfXwa0bBSDXA=";
}
