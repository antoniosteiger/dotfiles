# Public TCP forward for the Minecraft server on Arcticbox. The VPS only relays bytes over
# Tailscale (no frp needed: both ends are already on the tailnet); the server itself runs
# on Arcticbox (hosts/arcticbox). Socket-activated, so the Arcticbox name is resolved per
# connection and the VPS boots fine while Arcticbox is off.
{ config, pkgs, ... }:
{
  networking.firewall.allowedTCPPorts = [ 25565 ];

  systemd.sockets.minecraft-proxy = {
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "25565" ];
  };
  systemd.services.minecraft-proxy = {
    serviceConfig = {
      ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd --exit-idle-time=2min tonix-desktop:25565";
      DynamicUser = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
    };
  };
}
