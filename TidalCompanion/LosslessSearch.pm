package Plugins::TidalCompanion::LosslessSearch;

# Copyright (C) 2026 Matt Koopmans
# SPDX-License-Identifier: GPL-2.0-or-later

# Part of the library scan step: for each lossy album with no lossless
# version in the library, look for it on TIDAL. A match (same artist and
# album, lossless, at least 80% of the tracks) is added to TIDAL favorites,
# or kept for review if the user wants to review matches first, so TIDAL's
# import later in the same scan brings it into the library. A possible match
# (right artist and title, fewer of the tracks) is always kept for review.
#
# Each album is checked once; albums with nothing on TIDAL are checked again
# after RECHECK. Albums are known by folder and title (see Versions).

use strict;

use Slim::Schema;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Progress;

use Plugins::TidalCompanion::Library;
use Plugins::TidalCompanion::Rules qw(albumKey artistKey losslessCandidates tidalTracks judgeMatch);
use Plugins::TidalCompanion::State;
use Plugins::TidalCompanion::Versions;

use constant RECHECK    => 30 * 86400;
use constant CANDIDATES => 2;     # TIDAL albums whose tracks are compared, per album
use constant BATCH      => 20;

my $log   = logger('plugin.tidalcompanion');
my $prefs = preferences('plugin.tidalcompanion');

sub _wanted {
	my ($entry, $decision, $now) = @_;

	return 0 if $decision;                       # added or turned down by hand
	return 1 unless $entry;
	return 1 if $entry->{status} eq 'failed';
	return 1 if $entry->{status} eq 'none' && $now - ($entry->{checked} || 0) > RECHECK;
	return 0;
}

sub run {
	my ($class, $tidal, $state, $favoriteKeys) = @_;

	my $review    = $prefs->get('reviewLossless');
	$review = 1 unless defined $review;
	my $decisions = $prefs->get('losslessDecisions') || {};

	my $known = $state->{lossless} ||= {};
	my $now = time();

	my @todo = grep {
		_wanted($known->{ $_->{descriptor} }, $decisions->{ $_->{descriptor} }, $now)
	} @{ Plugins::TidalCompanion::Versions->lossyAlbumsWithoutLossless };

	my $progress = Slim::Utils::Progress->new({
		type  => 'importer',
		name  => 'plugin_tidalcompanion_lossless',
		total => scalar @todo,
		every => 1,
	});

	my ($done, @matches) = (0);

	foreach my $album (@todo) {
		$progress->update($album->{title});
		Slim::Schema->forceCommit;
		Plugins::TidalCompanion::State->save($state) unless ++$done % 25;

		my $entry = { checked => $now, localTitle => $album->{title}, artist => $album->{artist} };

		# already in TIDAL favorites: TIDAL's import brings it in
		my ($artistKey) = split /\|/, $album->{naturalKey}, 2;
		if (($favoriteKeys->{$artistKey} || {})->{ albumKey($album->{title}) }) {
			$known->{ $album->{descriptor} } = { %$entry, status => 'favorite' };
			next;
		}

		my $results = $tidal->searchAlbums("$album->{artist} $album->{title}");
		last if $tidal->stopped;

		my $candidates = losslessCandidates($results, $album->{artist}, $album->{title});

		my @compared;
		foreach my $candidate (grep { $_ } @$candidates[0 .. CANDIDATES - 1]) {
			my $tracks = $tidal->albumTracks($candidate->{id}) || next;
			push @compared, { album => $candidate, tracks => tidalTracks($tracks) };
		}
		last if $tidal->stopped;

		my $local = [ grep { $_->{url} =~ /^file:/ } @{ Plugins::TidalCompanion::Library->tracksOf($album->{id}) } ];
		my $verdict = judgeMatch($local, \@compared);

		$entry->{status} = $verdict->{status};

		if (my $tidalAlbum = $verdict->{album}) {
			$entry->{tidalId}     = $tidalAlbum->{id};
			$entry->{tidalTitle}  = $tidalAlbum->{version} && index($tidalAlbum->{title}, $tidalAlbum->{version}) < 0
				? "$tidalAlbum->{title} ($tidalAlbum->{version})" : $tidalAlbum->{title};
			$entry->{tidalTracks} = $tidalAlbum->{numberOfTracks};
			$entry->{matched}     = $verdict->{matched};
			$entry->{total}       = $verdict->{total};
		}

		# a match waits for review if the user wants to review first
		$entry->{status} = 'review' if $entry->{status} eq 'match' && $review;

		$known->{ $album->{descriptor} } = $entry;
		push @matches, $entry if $entry->{status} eq 'match';
	}

	my $added = 0;
	while (my @batch = splice(@matches, 0, BATCH)) {
		my $ok = $tidal->addFavoriteAlbums(map { $_->{tidalId} } @batch);

		foreach my $entry (@batch) {
			if ($ok) {
				$entry->{status} = 'added';
				$entry->{added} = $now;
				$log->warn("Lossless version added to TIDAL favorites: $entry->{artist} - $entry->{tidalTitle} ($entry->{tidalId})");
				$added++;
			}
			else {
				$entry->{status} = 'failed';
			}
		}
	}

	my %count;
	$count{ $_->{status} }++ foreach values %$known;

	$state->{losslessLastRun} = {
		time     => $now,
		checked  => $done,
		added    => $added,
		review   => $count{review} || 0,
		possible => $count{possible} || 0,
		stopped  => $tidal->stopped ? 1 : 0,
	};

	$log->warn("Lossless search: checked $done album(s), added $added; "
		. ($count{review} || 0) . ' match(es) and ' . ($count{possible} || 0) . ' possible match(es) to review');

	$progress->final;
	Slim::Schema->forceCommit;
}

1;
