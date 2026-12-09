package Plugins::TidalCompanion::Importer;

# Copyright (C) 2026 Matt Koopmans
# SPDX-License-Identifier: GPL-2.0-or-later

# A step in Lyrion's library scan, run just before the TIDAL plugin imports
# TIDAL favorites, so the TIDAL import that follows brings in what's added:
#   - new releases: for each album artist in the library, albums that have
#     appeared on TIDAL since the last check are added to TIDAL favorites. The
#     first time an artist is checked, what TIDAL has then is only noted;
#     filling in an artist's older albums is left to the artist menu item.
#   - lossless versions of lossy albums (see LosslessSearch)

use strict;

use Slim::Schema;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Progress;

use Plugins::TidalCompanion::Library;
use Plugins::TidalCompanion::LosslessSearch;
use Plugins::TidalCompanion::State;
use Plugins::TidalCompanion::Rules qw(albumKey artistKey favoriteKeys groupAlbums newAlbums);
use Plugins::TidalCompanion::TidalSync;
use Plugins::TidalCompanion::Views;

use constant CHECK_EVERY     => 20 * 3600;       # each artist at most this often
use constant RETRY_UNMATCHED => 30 * 86400;      # an artist not found on TIDAL
use constant BATCH           => 20;

my $log   = logger('plugin.tidalcompanion');
my $prefs = preferences('plugin.tidalcompanion');

sub initPlugin { if (main::SCANNER) {
	my ($class) = @_;

	# not for a scan of a single folder (same rule as the online library importers)
	return if $ARGV[-1] && 'onlinelibrary' ne $ARGV[-1];

	# the library view is rebuilt at the end of the scan
	Plugins::TidalCompanion::Views->init();

	return unless _pref('scanNewReleases', 0) || _pref('findLossless', 1);

	return unless Plugins::TidalCompanion::Library->tidalImportEnabled();

	Slim::Music::Import->addImporter($class, {
		type              => 'file',
		weight            => 190,   # after local files (1), before TIDAL (200)
		use               => 1,
		onlineLibraryOnly => 1,
	});

	return 1;
} }

sub startScan { if (main::SCANNER) {
	my ($class) = @_;

	eval { $class->run };
	$log->error("Checking TIDAL during the library scan failed: $@") if $@;

	Slim::Music::Import->endImporter($class);
} }

# Read a boolean setting with an explicit default (the scanner can run before
# the server has saved the defaults).
sub _pref {
	my ($pref, $default) = @_;
	my $value = $prefs->get($pref);
	return defined $value ? ($value ? 1 : 0) : ($default ? 1 : 0);
}

# The TIDAL artist and their albums, or nothing if the artist can't be found.
# An artist found by name is only accepted if TIDAL lists at least one album
# that is already in the library, so a namesake isn't mistaken for them.
sub _findArtist {
	my ($tidal, $artist, $state) = @_;

	if (my $id = $artist->{tidalId} || $state->{id}) {
		my $albums = $tidal->artistAlbums($id);
		return ($id, $albums) if $albums;
		return;
	}

	my @candidates = grep { artistKey($_->{name}) eq artistKey($artist->{name}) } @{ $tidal->searchArtists($artist->{name}) };

	foreach my $candidate (@candidates[0 .. ($#candidates < 2 ? $#candidates : 2)]) {
		my $albums = $tidal->artistAlbums($candidate->{id}) || next;
		my $groups = groupAlbums($albums);

		return ($candidate->{id}, $albums) if grep { $artist->{albumKeys}->{$_} } keys %$groups;
	}

	return;
}

sub run {
	my ($class) = @_;

	my $userId = Plugins::TidalCompanion::TidalSync->account;
	if (!$userId) {
		main::INFOLOG && $log->is_info && $log->info('No TIDAL account; not checking TIDAL');
		return;
	}

	my $tidal = Plugins::TidalCompanion::TidalSync->new($userId);
	if (!$tidal) {
		$log->warn('No TIDAL access yet; not checking TIDAL this time');
		return;
	}

	my $state = Plugins::TidalCompanion::State->load;
	if ($state->{tidalRetryAfter} && time() < $state->{tidalRetryAfter}) {
		my $wait = $state->{tidalRetryAfter} - time();
		$log->warn("Waiting ${wait}s before checking TIDAL again (Retry-After)");
		return;
	}
	delete $state->{tidalRetryAfter};

	# Albums already in TIDAL favorites count as in the library: they may not
	# have been imported yet (favorited since the last import, or a scan that
	# clears the library first, which removes TIDAL albums until TIDAL's import
	# runs after this step).
	my $favorites = $tidal->favoriteAlbums;
	if (!$favorites) {
		if (my $retryAfter = $tidal->retryAfter) {
			$state->{tidalRetryAfter} = time() + $retryAfter;
			Plugins::TidalCompanion::State->save($state);
		}
		$log->warn("Couldn't read your TIDAL favorites; not checking TIDAL this time");
		return;
	}
	my $favoriteKeys = favoriteKeys($favorites);

	Plugins::TidalCompanion::Library->clearCache;

	$class->_newReleases($tidal, $state, $favoriteKeys) if _pref('scanNewReleases', 0);
	Plugins::TidalCompanion::LosslessSearch->run($tidal, $state, $favoriteKeys) if _pref('findLossless', 1) && !$tidal->stopped;

	if (my $retryAfter = $tidal->retryAfter) {
		$state->{tidalRetryAfter} = time() + $retryAfter;
		$log->warn("Stopped early; TIDAL asked to slow down (waiting ${retryAfter}s). Carrying on next scan.");
	}
	elsif ($tidal->capReached) {
		$log->warn('Stopped for this scan after reaching the TIDAL request limit. Carrying on next scan.');
	}
	elsif ($tidal->stopped) {
		$log->warn('Stopped early; TIDAL refused or asked to slow down. Carrying on next scan.');
	}

	Plugins::TidalCompanion::State->save($state);
}

sub _newReleases {
	my ($class, $tidal, $state, $favoriteKeys) = @_;

	my $artists = Plugins::TidalCompanion::Library->artists;
	my @keys = sort keys %$artists;

	my $known = $state->{artists} ||= {};

	my $progress = Slim::Utils::Progress->new({
		type  => 'importer',
		name  => 'plugin_tidalcompanion_scan',
		total => scalar @keys,
		every => 1,
	});

	my $now = time();
	my ($checked, $done, @toAdd, %adding) = (0, 0);

	foreach my $key (@keys) {
		my $artist = $artists->{$key};
		$progress->update($artist->{name});

		# the scanner holds back database writes until a commit: without one the
		# server can't show the progress
		Slim::Schema->forceCommit;

		# keep what's been noted so far, in case the scan is stopped
		Plugins::TidalCompanion::State->save($state) unless ++$done % 25;

		my $artistState = $known->{$key} ||= {};

		next if $artistState->{checked} && $now - $artistState->{checked} < CHECK_EVERY;
		next if $artistState->{retryAfter} && $now < $artistState->{retryAfter};

		my ($id, $albums) = _findArtist($tidal, $artist, $artistState);

		last if $tidal->stopped;

		if (!$id) {
			$artistState->{retryAfter} = $now + RETRY_UNMATCHED;
			next;
		}

		$checked++;
		delete $artistState->{retryAfter};
		$artistState->{id} = $id;
		$artistState->{checked} = $now;

		my $seen = $artistState->{seen} ? { map { $_ => 1 } @{ $artistState->{seen} } } : undef;
		my %present = (%{ $artist->{albumKeys} }, %{ $favoriteKeys->{$key} || {} });
		my ($new, $current) = newAlbums($albums, $seen, \%present);

		# an album shared by two library artists is added once
		$new = [ grep { !$adding{ $_->{id} }++ } @$new ];

		# new albums are only noted as seen once they've been added
		my %newKeys = map { albumKey($_->{title}, $_->{version}) => 1 } @$new;
		my %all = map { $_ => 1 } @{ $artistState->{seen} || [] }, grep { !$newKeys{$_} } @$current;
		$artistState->{seen} = [ sort keys %all ];

		push @toAdd, map { { album => $_, artistKey => $key, artist => $artist->{name} } } @$new;
	}

	my $added = 0;
	while (my @batch = splice(@toAdd, 0, BATCH)) {
		if ($tidal->addFavoriteAlbums(map { $_->{album}->{id} } @batch)) {
			foreach (@batch) {
				my $album = $_->{album};
				push @{ $known->{ $_->{artistKey} }->{seen} }, albumKey($album->{title}, $album->{version});
				$log->warn("New release added to TIDAL favorites: $_->{artist} - $album->{title} ($album->{id})");
				$added++;
			}
		}
		else {
			$log->warn('Could not add to TIDAL favorites: ' . join(', ', map { "$_->{artist} - $_->{album}->{title}" } @batch));
		}
	}

	main::INFOLOG && $log->is_info && $log->info("Checked $checked artist(s) on TIDAL, added $added new release(s)");

	$progress->final;
	Slim::Schema->forceCommit;
}

1;
