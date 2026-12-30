# The UPS

Every cerberus host is plugged into an APC BX1500M. Its USB cable goes to java,
which reads it with [NUT](https://networkupstools.org) and shares the status over
the LAN (`ups::server`). The nodes with no battery of their own, zendesk,
blackrock, boba, bigmac and iffy, follow it from there (`ups::client`). The
laptops ride out an outage on their own batteries.

The network switch must be on one of the UPS's battery outlets, or the clients
can't hear java during an outage.

## What happens in an outage

**Today the clients only log.** `journalctl -t ups-event` on a client shows when
it would have shut down:

- the power has been out for 5 minutes (`node['ups']['client']['act_after_seconds']`), or
- the battery is low during an outage: under 8 minutes or 30% left
  (`node['ups']['low_battery']`).

The battery also reads as low while it recharges after a long outage. So on a low
battery the client asks java for the UPS's status, and acts only if the UPS is on
battery (`OB`). The other cases:

- **The status can't be read:** it acts. Java reported the low battery seconds
  earlier, so its silence more likely means the outage took it or the network down.
- **The mains is on:** it logs that it ignored the low battery. NUT won't report it
  again while it stays low, so the client also checks at the start of every outage,
  and acts at once if the battery is already low. If the status can't be read then,
  the 5 minutes still apply.
- **A forced shutdown has been ordered (`FSD`):** it acts on a low battery even with
  the mains on, since the UPS is about to cut its output. Nothing here orders one,
  and the client doesn't act on `FSD` without a low battery.

A client that loses contact with java during an outage still acts when its 5
minutes are up, but it can't hear that the power came back. Real shutdowns have
to settle what to do then.

## Rolling out

Converge java first, then the clients: `bin/run.sh <node>`. On java this replaces
the NUT config written there by hand on 2026-12-25.

Then check, on any client:

    upsc ups@192.168.1.23                 # the UPS, as java sees it
    journalctl -u nut-monitor -n 20       # "Communications with UPS ... established"

A client's first install takes under a minute; it may log that the UPS is
unavailable until java has been converged.

## Before turning real shutdowns on

A node that shuts down cleanly powers back on by itself only if it sees its power
go away and return, so the UPS has to cut its output once the nodes are off. This
UPS lists `load.off.delay` and `shutdown.reboot` but not NUT's usual
`shutdown.return`, so whether it comes back with the mains needs a live test.

Commanding the UPS needs a NUT user with a real password. That one is a secret and
must not go in this repo, which is public; the clients' login in
`cookbooks/ups/attributes/default.rb` can only read the status.
