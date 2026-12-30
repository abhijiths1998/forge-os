# forge-firewall

On by default. Refuses connections nobody on this computer asked for; everything
going out, and everything passing through (virtual machines, Docker, a
hotspot), is left alone.

**Why its own nftables table** and not ufw or firewalld: it is some thirty lines
of rules for `nft`, which every Arch computer has, loaded as one change. It has
only an input chain, so a mistake in it cannot cut off outgoing traffic, and it
never flushes or edits another table. ufw also refuses forwarded traffic by
default, which breaks Docker, libvirt and hotspots until it is configured;
firewalld is a daemon with zones that Forge would use none of.

Always let in: replies, this computer itself, ICMP and ICMPv6, DHCP and DHCPv6
answers, mDNS (printers, casting), virtual machines and containers on this
computer, and devices on its hotspot asking for an address or a name.

Switches (Temper, or `pkexec forge-firewall allow|deny NAME`): `phones` (KDE
Connect 1714-1764), `steam` (Steam on the local network), `ssh` (the ports sshd is set to, else 22).

Ports that Docker publishes (`docker run -p`) are reachable from the network as
before: Docker passes them through, past any rule for incoming connections.

A computer updated to 2.1 keeps a firewall it already had; otherwise this one is
switched on, with `ssh` on if remote login was enabled and `phones` on if a
phone was paired. Updates' "Go back" undoes it with everything else.

    test/run.sh     # in a network namespace of its own, never the computer's
