# The UPS every cerberus host is plugged into, an APC BX1500M (it reports itself
# as "Back-UPS XS 1500M"). ups::server runs on the node its USB cable goes to and
# ups::client on each node without a battery of its own.

# What NUT calls the UPS: <name>@<server>.
default['ups']['name'] = 'ups'

# The node holding the USB cable (java), and NUT's port.
default['ups']['server'] = '192.168.1.23'
default['ups']['port'] = 3493

# USB ids of the UPS, from `lsusb`.
default['ups']['usb']['vendor_id'] = '051d'
default['ups']['usb']['product_id'] = '0002'

# The battery counts as low at the first of these. The UPS's own thresholds, 120
# seconds and 10%, leave too little time to shut hosts down, zendesk's database
# last.
default['ups']['low_battery']['runtime_seconds'] = 480
default['ups']['low_battery']['charge_percent'] = 30

# The login the clients register with. NOT a secret, so it can live in this
# public repo: upsd answers status queries with no login at all, and this user
# has no right to command the UPS or to tell other hosts to shut down. ufw keeps
# the port to the LAN. A user that can command the UPS must never go here.
default['ups']['client']['username'] = 'client'
default['ups']['client']['password'] = 'not-a-secret'

# How long the power must be out before a client acts, in seconds. A low battery
# during an outage makes it act at once, whatever this says.
default['ups']['client']['act_after_seconds'] = 300
