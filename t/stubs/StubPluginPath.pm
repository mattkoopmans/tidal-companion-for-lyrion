package StubPluginPath;
# Lets "use Plugins::TidalCompanion::X" find TidalCompanion/X.pm in the repo.
use FindBin;
unshift @INC, sub {
	my (undef, $file) = @_;
	return unless $file =~ m{^Plugins/TidalCompanion/(.+)$};
	open(my $fh, '<', "$FindBin::Bin/../TidalCompanion/$1") or return;
	return $fh;
};
1;
