# Hour of the day (0-22, in the host's time zone) at which the weekly short
# self-tests start; the monthly long tests start an hour later. The cerberus
# nodes run in UTC, so 5-9 is the middle of the night in US Eastern. Each node's
# policy sets its own hour, so the nodes don't all test at once.
default['smartd']['start_hour'] = 5
