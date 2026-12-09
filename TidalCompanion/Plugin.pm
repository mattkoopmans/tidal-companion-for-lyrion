package Plugins::TidalCompanion::Plugin;

# Copyright (C) 2026 Matt Koopmans
# SPDX-License-Identifier: GPL-2.0-or-later

# TIDAL Companion: works alongside the TIDAL plugin and Lyrion's online
# library integration.
#   - lossy local albums play from their lossless TIDAL copy in the library
#   - lossy local albums can be looked up on TIDAL and added to favorites
#   - artists' missing albums can be added from TIDAL
#   - the library scan adds artists' new releases from TIDAL, and finds
#     lossless versions of lossy albums

use strict;

use base qw(Slim::Plugin::OPMLBased);

use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Timers;

use Plugins::TidalCompanion::Library;

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.tidalcompanion',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_TIDALCOMPANION',
});

my $prefs = preferences('plugin.tidalcompanion');

$prefs->init({
	swapLossy       => 1,
	scanNewReleases => 0,
	findLossless    => 1,
	reviewLossless  => 1,
});

sub initPlugin {
	my ($class) = @_;

	require Plugins::TidalCompanion::AppMenu;

	# the TIDAL Companion entry in the apps menu
	$class->SUPER::initPlugin(
		feed   => \&Plugins::TidalCompanion::AppMenu::feed,
		tag    => 'tidalcompanion',
		is_app => 1,
	);

	if (main::WEBUI) {
		require Plugins::TidalCompanion::Settings;
		Plugins::TidalCompanion::Settings->new();
	}

	require Plugins::TidalCompanion::Swap;
	Plugins::TidalCompanion::Swap->init();

	require Plugins::TidalCompanion::Menus;
	Plugins::TidalCompanion::Menus->init();

	require Plugins::TidalCompanion::Views;
	Plugins::TidalCompanion::Views->init();
	Slim::Utils::Timers::setTimer(undef, time() + 30, sub {
		return if Slim::Music::Import->stillScanning;
		my $data = Slim::Utils::PluginManager->dataForPlugin($class) || {};
		Plugins::TidalCompanion::Views->buildIfNeeded($data->{version});
	});

	# what's in the library may have changed
	Slim::Control::Request::subscribe(
		sub { Plugins::TidalCompanion::Library->clearCache },
		[['rescan'], ['done']],
	);
	Slim::Control::Request::subscribe(
		sub { Plugins::TidalCompanion::Library->clearCache },
		[['library'], ['changed']],
	);
}

sub getDisplayName { 'PLUGIN_TIDALCOMPANION' }

1;
