{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:

let
  giteaRunnerEnable = true;
  giteaRunnerPackages = with pkgs; [ bash coreutils curl gawk gitMinimal gnused nodejs wget nix openssh ];
in
{
  imports = [
    ./hardware-configuration.nix
    ../common/base.nix
    ../common/desktop.nix
    inputs.sops-nix.nixosModules.sops
    ../../modules/sops-host.nix
    ../../modules/restic-server.nix
  ];

  system.stateVersion = "25.11"; # Never change

  networking.hostName = "tonix-desktop";

  # Receives the VPS backups (append-only restic REST server, Tailscale only). Shipped OFF so
  # a rebuild changes nothing until the storage exists. To switch on (docs/vps.md, "Arcticbox"):
  # mount the big disk at dataDir, create secrets/arcticbox.yaml, set enable = true.
  sopsHost.name = "arcticbox";
  services.resticBackupServer = {
    enable = false; # TODO: flip once /srv/restic is a real mount and the secrets exist
    dataDir = "/srv/restic";
    htpasswdFile = config.sops.secrets."restic/server_htpasswd".path;
    repos.vps.passwordFile = config.sops.secrets."restic/vps_password".path;
  };
  sops.secrets = lib.mkMerge [
    (lib.mkIf config.services.resticBackupServer.enable {
      "restic/vps_password".owner = "restic";
      "restic/server_htpasswd".owner = "restic";
    })
    (lib.mkIf giteaRunnerEnable {
      "gitea/runner_env" = { }; # contents: TOKEN=<registration token>
      "gitea/runner_env_website" = { }; # the same, from the website org
    })
  ];

  # Gitea Actions runner for the startup's self-hosted Gitea.
  # Needs secrets/arcticbox.yaml (gitea.runner_env). Setup from scratch:
  #  1. Gitea: Site/Org/Repo settings > Actions > Runners > Create new runner, copy the token.
  #  2. sops secrets/arcticbox.yaml: add `gitea: { runner_env: "TOKEN=<token>" }`.
  #  3. Set the instance URL below, flip giteaRunnerEnable = true, rebuild.
  # Jobs run directly on the host (label ":host") as the module's unprivileged dynamic user,
  # no Docker. Nix builds go through the nix daemon's sandbox. Do not add this user to
  # trusted-users. Use `runs-on: nix-arcticbox` in workflows.
  # A runner token only covers the owner it was created under (a repo or an org), so each org
  # gets its own instance: `arcticbox` for sw, `website` for website (gitea.runner_env_website).
  services.gitea-actions-runner = lib.mkIf giteaRunnerEnable {
    package = pkgs.gitea-actions-runner;
    instances.website = {
      enable = true;
      name = "arcticbox-website";
      url = "https://gitea.duneo.io";
      tokenFile = config.sops.secrets."gitea/runner_env_website".path;
      labels = [ "nix-arcticbox:host" ];
      hostPackages = giteaRunnerPackages;
      settings = {
        runner.capacity = 1; # deploys must not overlap
        runner.timeout = "1h";
        cache.enabled = false;
      };
    };
    instances.arcticbox = {
      enable = true;
      name = "arcticbox";
      url = "https://gitea.duneo.io";
      tokenFile = config.sops.secrets."gitea/runner_env".path;
      labels = [ "nix-arcticbox:host" ];
      hostPackages = giteaRunnerPackages;
      settings = {
        runner.capacity = 1;
        runner.timeout = "3h";
        cache.enabled = false;
        # One cargo target dir for all jobs and runs, so dependencies are not rebuilt every
        # time. Safe with capacity 1 (never two cargo runs at once). Cargo never cleans it,
        # so the timer below wipes it every day.
        runner.envs.CARGO_TARGET_DIR = "/var/lib/gitea-runner/arcticbox/cargo-target";
      };
    };
  };

  # systemd mounts a DynamicUser's state dir noexec, which breaks cargo build scripts and any
  # other binary a job builds inside the workspace.
  systemd.services.gitea-runner-arcticbox = lib.mkIf giteaRunnerEnable {
    serviceConfig.ExecPaths = [ "/var/lib/private/gitea-runner" ];
  };
  systemd.services.gitea-runner-website = lib.mkIf giteaRunnerEnable {
    serviceConfig.ExecPaths = [ "/var/lib/private/gitea-runner" ];
  };

  # Daily wipe of the shared cargo target dir (it reached 158G in a day without one). The
  # next CI run after it is a cold build. A job running at that moment fails and needs a rerun.
  systemd.services.gitea-runner-cargo-target-wipe = lib.mkIf giteaRunnerEnable {
    description = "Wipe the Gitea runner's cargo target dir";
    serviceConfig.Type = "oneshot";
    script = "rm -rf /var/lib/private/gitea-runner/arcticbox/cargo-target";
    startAt = "*-*-* 04:00:00";
  };

  # Compressed swap in RAM, used before the NVMe swap partition (higher priority).
  zramSwap.enable = true;

  # Desktop-specific: No power management needed
  powerManagement.enable = false;

  environment.systemPackages = with pkgs; [
    blender
    davinci-resolve # needs the ROCm OpenCL ICD below on AMD
    opencode
    bitwarden-desktop
    (writeShellScriptBin "mc-cmd" ''echo "$*" > /run/minecraft.stdin'') # Minecraft console
    # Dungeons, Dragons and Space Shuttles v1 = Minecraft 1.12.2 + Forge, which needs Java 8.
    # Install the pack in Prism from CurseForge ("Dungeons, Dragons and Space Shuttles", v1).
    (prismlauncher.override { jdks = [ jdk8 jdk25 ]; })
  ];

  # Bitwarden's SSH agent replaces the stock ssh-agent (keys live in the vault). Enable it in
  # the app: Settings > SSH agent. Its socket is ~/.bitwarden-ssh-agent.sock.
  programs.ssh.startAgent = lib.mkForce false;
  # The first value ssh finds wins: runner jobs keep the agent they start themselves (the DUNEO
  # site deploy loads its key from a Gitea secret into one, website/site .gitea/workflows/).
  programs.ssh.extraConfig = ''
    Match localuser gitea-runner-*
      IdentityAgent SSH_AUTH_SOCK
    Match all
    IdentityAgent ~/.bitwarden-ssh-agent.sock

    Host prod-public-web
      HostName 212.132.83.198
  '';
  # DUNEO: the web server (deploys) and Gitea (the site's git dependencies over SSH).
  programs.ssh.knownHosts = {
    duneo-prod-public-web = {
      hostNames = [ "prod-public-web" "212.132.83.198" ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILrdUh/S2Ifwkty/ROzUpubkrtFL2mzMuOfPXhxZIh8M";
    };
    duneo-gitea = {
      hostNames = [ "gitea.duneo.io" ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIG4hhyOJiulPwlE1nz3LK5mg3tj+G2qNry9ptkw23y9K";
    };
  };
  environment.sessionVariables.SSH_AUTH_SOCK = "$HOME/.bitwarden-ssh-agent.sock";

  # Minecraft server for DD&SS v1. Unpack the CurseForge *server pack* into /srv/minecraft
  # (owned by minecraft), accept eula.txt, then `sudo systemctl start minecraft`.
  # Starts at boot. Reached from the VPS (mc.steiger.ing) over Tailscale only.
  users.users.minecraft = {
    isSystemUser = true;
    group = "minecraft";
    home = "/srv/minecraft";
    createHome = true;
  };
  users.groups.minecraft = { };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 25565 ];
  # Console input: `mc-cmd op SomeName`, `mc-cmd say hi`, `mc-cmd stop`. Output is in the journal.
  systemd.sockets.minecraft = {
    socketConfig = {
      ListenFIFO = "/run/minecraft.stdin";
      SocketMode = "0660";
      SocketUser = "minecraft";
      SocketGroup = "minecraft";
      RemoveOnStop = true;
      FlushPending = true;
    };
  };
  users.users.toni.extraGroups = [ "minecraft" ];
  systemd.services.minecraft = {
    description = "Minecraft (DD&SS v1, Forge 1.12.2)";
    wantedBy = [ "multi-user.target" ]; # start at boot
    after = [ "network.target" ];
    requires = [ "minecraft.socket" ]; # the console FIFO must exist (StandardInput=socket)
    serviceConfig = {
      User = "minecraft";
      WorkingDirectory = "/srv/minecraft";
      # Adjust the jar name to what the server pack ships (ls /srv/minecraft).
      ExecStart = "${pkgs.bash}/bin/bash -c 'exec ${pkgs.jdk8}/bin/java -Xms2G -Xmx12G -jar forge*.jar nogui'";
      StandardInput = "socket"; # console: see minecraft.socket / `mc-cmd`
      StandardOutput = "journal";
      StandardError = "journal";
      Restart = "on-failure";
    };
  };

  # Local LLMs on the 7800 XT (16GB VRAM, gfx1101) via ROCm
  services.ollama = {
    enable = true;
    package = pkgs.ollama-rocm;
    loadModels = [ "qwen3:14b" ];
    environmentVariables = {
      OLLAMA_CONTEXT_LENGTH = "65536";
      OLLAMA_FLASH_ATTENTION = "1";
      OLLAMA_KV_CACHE_TYPE = "q8_0"; # halves KV cache VRAM so 64k fits next to the 14b weights
    };
  };

  hardware.graphics.extraPackages = [ pkgs.rocmPackages.clr.icd ]; # OpenCL for DaVinci Resolve

  programs.steam = {
    enable = true;
    remotePlay.openFirewall = true;
    dedicatedServer.openFirewall = true;
    localNetworkGameTransfers.openFirewall = true;
    gamescopeSession.enable = true;
  };
  programs.gamemode.enable = true;
  programs.gamescope.enable = true;
}
