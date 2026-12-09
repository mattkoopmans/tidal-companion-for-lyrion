package Plugins::TidalCompanion::State;

# Copyright (C) 2026 Matt Koopmans
# SPDX-License-Identifier: GPL-2.0-or-later

# What the library scan steps have noted (artists checked for new releases,
# albums checked for lossless versions), kept in tidalcompanion.json in
# Lyrion's cache folder. Written by the scanner; read by the server for the
# menus.

use strict;

use File::Basename qw(dirname);
use File::Spec::Functions qw(catfile);
use File::Temp;
use JSON::XS;

use Slim::Utils::Log;
use Slim::Utils::Prefs;

my $log = logger('plugin.tidalcompanion');

sub file {
	return catfile(preferences('server')->get('cachedir'), 'tidalcompanion.json');
}

sub load {
	my $file = file();
	return {} unless -e $file;

	open(my $fh, '<', $file) or return {};
	local $/;
	my $content = <$fh>;
	close $fh;

	# versions before 0.4 wrote the file without UTF-8 encoding
	my $state = eval { JSON::XS->new->utf8->decode($content) } || eval { JSON::XS->new->decode($content) };

	return ref $state eq 'HASH' ? $state : {};
}

sub save {
	my ($class, $state) = @_;

	my $file = file();
	my $dir  = dirname($file);
	my $json = JSON::XS->new->utf8->canonical->encode($state);

	my $fh = eval {
		File::Temp->new(
			TEMPLATE => 'tidalcompanion.json.XXXXXX',
			DIR      => $dir,
			UNLINK   => 0,
		);
	};
	if (!$fh) {
		$log->error("Couldn't create temp file in $dir: $@");
		return;
	}

	my $temp = $fh->filename;
	my $ok = print($fh $json) && close($fh);
	if (!$ok) {
		$log->error("Couldn't save $temp: $!");
		unlink $temp;
		return;
	}

	if (!rename($temp, $file)) {
		$log->error("Couldn't save $file: $!");
		unlink $temp;
	}
}

1;
