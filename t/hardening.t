use strict;
use warnings;

use File::Spec::Functions qw(catfile);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;

use lib "$FindBin::Bin/stubs";
use StubMain;
use StubPluginPath;

BEGIN {
	# Provide a minimal JSON::XS shim backed by core JSON::PP so this test
	# runs cleanly without requiring the optional XS module.
	no warnings 'redefine';
	require JSON::XS;
	*JSON::XS::new         = sub { JSON::PP->new };
	*JSON::XS::decode_json = sub { JSON::PP::decode_json($_[0]) };
	*JSON::XS::encode_json = sub { JSON::PP::encode_json($_[0]) };
}

require Plugins::TidalCompanion::TidalSync;
require Plugins::TidalCompanion::State;
require Plugins::TidalCompanion::Importer;

# --- TidalSync ID validation, request cap, and Retry-After ------------------

{
	my @calls;
	no warnings qw(redefine once);
	local *Slim::Utils::Cache::new = sub { bless {}, 'Mock::Cache' };
	local *Mock::Cache::get        = sub { return 'test-token' };
	local *Slim::Networking::SimpleSyncHTTP::new = sub { bless {}, 'Mock::HTTP' };
	local *Mock::HTTP::get  = sub { push @calls, ['GET',  $_[1]]; return bless { code => 200, content => '{"items":[]}' }, 'Mock::Resp' };
	local *Mock::HTTP::post = sub { push @calls, ['POST', $_[1]]; return bless { code => 200, content => '' }, 'Mock::Resp' };
	local *Mock::Resp::code    = sub { $_[0]->{code} };
	local *Mock::Resp::content = sub { $_[0]->{content} };

	ok(!Plugins::TidalCompanion::TidalSync->new('../admin'), 'rejects path traversal userId');
	ok(!Plugins::TidalCompanion::TidalSync->new('123?foo=bar'), 'rejects query injection userId');
	ok(!Plugins::TidalCompanion::TidalSync->new('abc'), 'rejects non-numeric userId');

	my $tidal = Plugins::TidalCompanion::TidalSync->new('12345');
	ok($tidal, 'accepts numeric userId');

	ok(!defined $tidal->albumTracks('../users/1'), 'rejects path traversal albumId');
	ok(!defined $tidal->artistAlbums('42#frag'), 'rejects non-numeric artistId');
	is($tidal->addFavoriteAlbums('../bad', 'not-an-id'), 0, 'rejects all invalid album IDs');
	is(scalar @calls, 0, 'invalid IDs make zero HTTP requests');

	# Retry-After parsing on 429
	my $resp429 = bless { code => 429, retry => '120' }, 'Mock::Resp429';
	{
		package Mock::Resp429;
		sub code   { $_[0]->{code} }
		sub header { $_[1] eq 'Retry-After' ? $_[0]->{retry} : undef }
	}
	$tidal->_failed('test', $resp429);
	ok($tidal->stopped, '429 stops the client');
	is($tidal->retryAfter, 120, 'Retry-After seconds captured on 429');

	# Retry-After capped at MAX_RETRY_AFTER
	my $tidalCap = Plugins::TidalCompanion::TidalSync->new('12345');
	$tidalCap->_failed('test', bless { code => 429, retry => '9999999' }, 'Mock::Resp429');
	is($tidalCap->retryAfter, Plugins::TidalCompanion::TidalSync::MAX_RETRY_AFTER(), 'Retry-After capped at max');

	# Non-numeric Retry-After ignored cleanly
	my $tidalBadHeader = Plugins::TidalCompanion::TidalSync->new('12345');
	$tidalBadHeader->_failed('test', bless { code => 429, retry => 'not-a-number' }, 'Mock::Resp429');
	ok(!defined $tidalBadHeader->retryAfter, 'non-numeric Retry-After ignored');

	# Per-scan request cap
	my $tidalLimit = Plugins::TidalCompanion::TidalSync->new('12345');
	$tidalLimit->{requests} = Plugins::TidalCompanion::TidalSync::MAX_REQUESTS();
	ok(!$tidalLimit->_nextRequest, 'blocks once MAX_REQUESTS is reached');
	ok($tidalLimit->capReached, 'capReached flag is set');
	ok($tidalLimit->stopped, 'stopped flag is set at cap');
}

# --- State atomic save ------------------------------------------------------

{
	my $dir = tempdir(CLEANUP => 1);
	no warnings 'redefine';
	local *Stub::Prefs::get = sub { $_[1] eq 'cachedir' ? $dir : undef };

	Plugins::TidalCompanion::State->save({ artists => { test => { id => 1 } } });

	my $loaded = Plugins::TidalCompanion::State->load;
	is_deeply($loaded, { artists => { test => { id => 1 } } }, 'State->save and load round-trip cleanly');

	opendir(my $dh, $dir) or die $!;
	my @files = sort grep { !/^\./ } readdir $dh;
	closedir $dh;
	is_deeply(\@files, ['tidalcompanion.json'], 'no temporary files left behind after atomic save');
}

# --- Importer defaults ------------------------------------------------------

{
	no warnings 'redefine';
	local *Stub::Prefs::get = sub { undef };

	is(Plugins::TidalCompanion::Importer::_pref('scanNewReleases', 0), 0, 'scanNewReleases defaults to off (opt-in)');
	is(Plugins::TidalCompanion::Importer::_pref('findLossless', 1), 1, 'findLossless defaults to on');
}

done_testing();
