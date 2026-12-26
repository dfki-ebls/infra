{ caddy }:
caddy.withPlugins {
  plugins = [
    "github.com/porech/caddy-maxmind-geolocation@v1.0.3"
  ];
  hash = "sha256-407oJ3wmcQF5NmahlojxGra9+LVP5k6+aTfE9rjm1uw=";
}
