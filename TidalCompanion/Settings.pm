package Plugins::TidalCompanion::Settings;

# Copyright (C) 2026 Matt Koopmans
# SPDX-License-Identifier: GPL-2.0-or-later

use strict;

use base qw(Slim::Web::Settings);

use Slim::Utils::Prefs;

my $prefs = preferences('plugin.tidalcompanion');

sub name {
	return Slim::Web::HTTP::CSRF->protectName('PLUGIN_TIDALCOMPANION');
}

sub page {
	return Slim::Web::HTTP::CSRF->protectURI('plugins/TidalCompanion/settings/basic.html');
}

sub prefs {
	return ($prefs, qw(swapLossy scanNewReleases findLossless reviewLossless));
}

1;
