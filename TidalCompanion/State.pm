package Plugins::TidalCompanion::State;

# What the library scan steps have noted (artists checked for new releases,
# albums checked for lossless versions), kept in tidalcompanion.json in
# Lyrion's cache folder. Written by the scanner; read by the server for the
# menus.

use strict;

use File::Spec::Functions qw(catfile);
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
	my $temp = "$file.tmp";

	if (open(my $fh, '>', $temp)) {
		print $fh JSON::XS->new->utf8->canonical->encode($state);
		close $fh;
		rename($temp, $file) or $log->error("Couldn't save $file: $!");
	}
	else {
		$log->error("Couldn't save $temp: $!");
	}
}

1;
