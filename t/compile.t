use strict;
use warnings;

# Compiles every module of the plugin against small stand-ins for Lyrion's
# own modules (t/stubs), so a syntax error can't be released.

use FindBin;
use Test::More;

my $dir = "$FindBin::Bin/../TidalCompanion";
opendir(my $dh, $dir) or die "Can't read $dir: $!";
my @modules = sort grep { /\.pm$/ } readdir $dh;
closedir $dh;

foreach my $module (@modules) {
	my $pid = open(my $out, '-|');
	die "Can't fork: $!" unless defined $pid;

	if (!$pid) {
		open(STDERR, '>&', \*STDOUT);
		exec($^X, '-c', "-I$FindBin::Bin/stubs", '-MStubMain', '-MStubPluginPath', "$dir/$module");
	}

	my $output = do { local $/; <$out> };
	close $out;

	ok($? == 0, "$module compiles") or diag($output);
}

done_testing();
