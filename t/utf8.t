use strict;
use warnings;

# A module with characters beyond ASCII in it (such as "·" or "–") must say
# "use utf8", or Perl reads them as bytes and they show up garbled in menus.

use FindBin;
use Test::More;

my $dir = "$FindBin::Bin/../TidalCompanion";
opendir(my $dh, $dir) or die "Can't read $dir: $!";

foreach my $module (sort grep { /\.pm$/ } readdir $dh) {
	open(my $fh, '<:raw', "$dir/$module") or die "Can't read $module: $!";
	my $code = do { local $/; <$fh> };
	close $fh;

	next unless $code =~ /[^\x00-\x7F]/;
	like($code, qr/^use utf8;/m, "$module has non-ASCII text and says use utf8");
}

done_testing();
