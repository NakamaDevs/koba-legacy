# Mise owns the dependency order. Each task runs its own fixed check.
use strict;
use warnings;
use JSON::PP;
use Fcntl qw(O_WRONLY O_CREAT O_EXCL);

my %commands = (
    'check:stories'    => [[qw(elixir scripts/stories.exs format --check)]],
    'security:secrets' => [[qw(gitleaks git --no-banner --redact=100 .)]],
    'verify:static'    => [[qw(mix format --check-formatted)], [qw(mix compile --warnings-as-errors)]],
    'verify:assets'    => [[qw(mix do tailwind koba + esbuild koba)]],
    'verify:test'      => [[qw(perl scripts/test_run.pl 3)]],
);
my $name = shift // '';
die "Unknown check.\n" unless exists $commands{$name} && !@ARGV;

my $folder = $ENV{KOBA_VERIFY_RESULTS};
my $revision = $folder ? clean_revision() : '';
$revision = '' if $revision ne ($ENV{KOBA_VERIFY_REVISION} // '');
my $retryable = $name eq 'verify:static' || $name eq 'verify:assets';

for my $attempt (1, 2) {
    my $start = time;
    my $status = check();
    my $unchanged = $revision && clean_revision() eq $revision;
    if ($folder) {
        my $record = encode_json({ name => $name, status => $status, attempt => $attempt,
            seconds => time - $start, commit => $unchanged ? $revision : '' });
        sysopen(my $file, "$folder/$name-$attempt.json", O_WRONLY | O_CREAT | O_EXCL, 0600)
            or die "Cannot record this check.\n";
        print {$file} $record or die "Cannot record this check.\n";
        close $file or die "Cannot record this check.\n";
    }
    exit $status unless $status == 75 && $retryable && $unchanged && $attempt == 1;
    print "Retry $name once on the same commit.\n";
}

sub check {
    for my $command (@{ $commands{$name} }) {
        local $ENV{MIX_ENV} = 'test' if $command->[1] eq 'compile' || $name eq 'verify:assets';
        my $result = system { $command->[0] } @$command;
        return 127 if $result == -1;
        return 128 + ($result & 127) if $result & 127;
        return $result >> 8 if $result;
    }
    return 0;
}

sub clean_revision {
    my $head = qx(git rev-parse --verify HEAD);
    return '' if $? || $head !~ /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\n\z/;
    chomp $head;
    my $changes = qx(git --no-optional-locks status --porcelain -z --untracked-files=all);
    return $? || length($changes) ? '' : $head;
}
