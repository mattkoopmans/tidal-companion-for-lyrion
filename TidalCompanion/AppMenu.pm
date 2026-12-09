package Plugins::TidalCompanion::AppMenu;

# Copyright (C) 2026 Matt Koopmans
# SPDX-License-Identifier: GPL-2.0-or-later

# The TIDAL Companion entry in Lyrion's apps menu: the lossless search's
# results (matches and possible matches to review, what it added) and a way
# to start it now.

use strict;
use utf8;

use Slim::Utils::DateTime;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(cstring);

use Plugins::TidalCompanion::Menus;
use Plugins::TidalCompanion::State;

use constant ADD_BATCH => 50;

my $log   = logger('plugin.tidalcompanion');
my $prefs = preferences('plugin.tidalcompanion');

sub _text {
	my ($cb, @lines) = @_;
	$cb->({ items => [ map { { type => 'text', name => $_ } } @lines ] });
}

# The lossless search's entries with status $status not yet decided by hand,
# as [ descriptor, entry ], by artist and title.
sub _entries {
	my ($state, @statuses) = @_;

	my %wanted = map { $_ => 1 } @statuses;
	my $decisions = $prefs->get('losslessDecisions') || {};
	my $lossless = $state->{lossless} || {};

	return sort {
		lc($a->[1]->{artist} || '') cmp lc($b->[1]->{artist} || '')
		|| lc($a->[1]->{localTitle} || '') cmp lc($b->[1]->{localTitle} || '')
	} map { [ $_, $lossless->{$_} ] } grep {
		$wanted{ $lossless->{$_}->{status} || '' } && !$decisions->{$_}
	} keys %$lossless;
}

sub feed {
	my ($client, $cb) = @_;

	my $state = Plugins::TidalCompanion::State->load;
	my $run = $state->{losslessLastRun};

	my @review   = _entries($state, 'review');
	my @possible = _entries($state, 'possible');
	my @added    = _entries($state, 'added');
	push @added, map { [ $_, $state->{lossless}->{$_} ] } grep {
		(($prefs->get('losslessDecisions') || {})->{$_} || '') eq 'added' && $state->{lossless}->{$_}
	} keys %{ $prefs->get('losslessDecisions') || {} };

	my @items;

	push @items, {
		type => 'text',
		name => $run
			? cstring($client, 'PLUGIN_TIDALCOMPANION_LAST_SEARCH',
				Slim::Utils::DateTime::shortDateF($run->{time}) . ' ' . Slim::Utils::DateTime::timeF($run->{time}),
				$run->{checked}, $run->{added})
			: cstring($client, 'PLUGIN_TIDALCOMPANION_NOT_SEARCHED_YET'),
	};

	my $on = $prefs->get('findLossless');
	push @items, { type => 'text', name => cstring($client, 'PLUGIN_TIDALCOMPANION_SEARCH_OFF') }
		if defined $on && !$on;

	push @items, {
		type => 'link',
		name => cstring($client, 'PLUGIN_TIDALCOMPANION_SEARCH_NOW'),
		url  => \&searchNow,
	};

	if (@review) {
		push @items, {
			type  => 'link',
			name  => cstring($client, 'PLUGIN_TIDALCOMPANION_TO_REVIEW', scalar @review),
			items => [
				{
					type => 'link',
					name => cstring($client, 'PLUGIN_TIDALCOMPANION_ADD_ALL', scalar @review),
					url  => \&decide,
					passthrough => [{ action => 'add', entries => [ map { _brief($_) } @review ] }],
				},
				map { _entryItem($client, $_) } @review,
			],
		};
	}

	push @items, {
		type  => 'link',
		name  => cstring($client, 'PLUGIN_TIDALCOMPANION_POSSIBLE', scalar @possible),
		items => [ map { _entryItem($client, $_) } @possible ],
	} if @possible;

	push @items, {
		type  => 'link',
		name  => cstring($client, 'PLUGIN_TIDALCOMPANION_ADDED_BY_SEARCH', scalar @added),
		items => [ map {
			my $entry = $_->[1];
			my $byArtist = cstring($client, 'PLUGIN_TIDALCOMPANION_BY', $entry->{localTitle}, $entry->{artist});
			+{ type => 'text', name => $byArtist, line1 => $byArtist,
				line2 => "TIDAL: $entry->{tidalTitle}" }
		} @added ],
	} if @added;

	$cb->({ items => \@items });
}

sub _brief {
	my ($pair) = @_;
	my ($descriptor, $entry) = @$pair;
	return { descriptor => $descriptor, tidalId => $entry->{tidalId}, title => "$entry->{artist} - $entry->{tidalTitle}" };
}

# A match or possible match, opening onto adding it or turning it down.
sub _entryItem {
	my ($client, $pair) = @_;
	my ($descriptor, $entry) = @$pair;

	my $details = join(' · ', grep { $_ }
		"TIDAL: $entry->{tidalTitle}",
		cstring($client, 'PLUGIN_TIDALCOMPANION_N_OF_TRACKS', $entry->{matched} || 0, $entry->{total} || 0),
	);

	my $byArtist = cstring($client, 'PLUGIN_TIDALCOMPANION_BY', $entry->{localTitle}, $entry->{artist});

	return {
		type  => 'link',
		name  => "$byArtist ($details)",
		line1 => $byArtist,
		line2 => $details,
		items => [
			{
				type => 'link',
				name => cstring($client, 'PLUGIN_TIDALCOMPANION_ADD_TO_FAVORITES'),
				url  => \&decide,
				passthrough => [{ action => 'add', entries => [ _brief($pair) ] }],
			},
			{
				type => 'link',
				name => cstring($client, 'PLUGIN_TIDALCOMPANION_NOT_SAME'),
				url  => \&decide,
				passthrough => [{ action => 'reject', entries => [ _brief($pair) ] }],
			},
		],
	};
}

sub _remember {
	my ($decision, @entries) = @_;

	my $decisions = { %{ $prefs->get('losslessDecisions') || {} } };
	$decisions->{ $_->{descriptor} } = $decision foreach @entries;
	$prefs->set('losslessDecisions', $decisions);
}

sub decide {
	my ($client, $cb, $args, $params) = @_;

	my @entries = grep { ref $_ eq 'HASH' && defined $_->{tidalId} && $_->{tidalId} =~ /^\d+$/ } @{ $params->{entries} || [] };
	return _text($cb, cstring($client, 'PLUGIN_TIDALCOMPANION_CANT_CHANGE')) unless @entries;

	if ($params->{action} eq 'reject') {
		_remember('rejected', @entries);
		return _text($cb, cstring($client, 'PLUGIN_TIDALCOMPANION_TURNED_DOWN'));
	}

	return _text($cb, cstring($client, 'PLUGIN_TIDALCOMPANION_TIDAL_NOT_READY'))
		unless Plugins::TidalCompanion::Menus::_tidalReady();

	my $api = Plugins::TidalCompanion::Menus::_api($client);
	my @queue = @entries;

	# Then read the favorites back: only albums that are really there count as
	# added; the others stay in the list to try again.
	my $finish = sub {
		$api->getFavorites(sub {
			my $favorites = shift;
			my %inFavorites = map { ($_->{id} || '') => 1 } grep { ref $_ eq 'HASH' } @{ $favorites || [] };

			my @added   = grep {  $inFavorites{ $_->{tidalId} } } @entries;
			my @missing = grep { !$inFavorites{ $_->{tidalId} } } @entries;

			_remember('added', @added);
			$log->warn('Lossless version added to TIDAL favorites: ' . join(', ', map { "$_->{title} ($_->{tidalId})" } @added)) if @added;
			$log->warn('Not in TIDAL favorites after adding: ' . join(', ', map { "$_->{title} ($_->{tidalId})" } @missing)) if @missing;

			my @lines = (cstring($client, 'PLUGIN_TIDALCOMPANION_ADDED_N', scalar @added));
			push @lines, cstring($client, 'PLUGIN_TIDALCOMPANION_NOT_ADDED', scalar @missing) if @missing;
			push @lines, Plugins::TidalCompanion::Menus::updateLibrarySoon()
				? cstring($client, 'PLUGIN_TIDALCOMPANION_LIBRARY_UPDATING')
				: cstring($client, 'PLUGIN_TIDALCOMPANION_NO_ONLINE_LIBRARY') if @added;

			_text($cb, @lines);
		}, 'albums', 1);
	};

	# TIDAL takes a few albums per request; many are sent in batches
	my $next;
	$next = sub {
		my @batch = splice(@queue, 0, ADD_BATCH);
		return $finish->() unless @batch;

		$api->updateFavorite($next, 'add', 'album', join(',', map { $_->{tidalId} } @batch));
	};

	$next->();
}

sub searchNow {
	my ($client, $cb) = @_;

	return _text($cb, cstring($client, 'PLUGIN_TIDALCOMPANION_SCAN_RUNNING')) if Slim::Music::Import->stillScanning;

	Slim::Control::Request::executeRequest(undef, ['rescan', 'onlinelibrary']);
	_text($cb, cstring($client, 'PLUGIN_TIDALCOMPANION_SEARCH_STARTED'));
}

1;
