#
# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)
# SPDX-License-Identifier: MIT.
#

# Validate before the launcher starts any services. No connections or writes.
set root [file dirname [file dirname [file normalize [info script]]]]
source [file join $root tcl config.tcl]
set ::env(ENV) LOCAL
set config [::app_config::lambda_config $root]
::app_config::request_monitor $config
::app_config::valkey $config
