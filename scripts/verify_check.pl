# Mise owns the dependency order. Each task runs its own fixed check.
use strict;
use warnings;
use JSON::PP;
use Fcntl qw(O_WRONLY O_CREAT O_EXCL LOCK_EX LOCK_NB);

my %commands = (
    'check:stories'    => [[qw(elixir scripts/stories.exs format --check)]],
    'security:secrets' => [[qw(gitleaks git --no-banner --redact=100 .)]],
    'verify:static'    => [[qw(mix format --check-formatted)], [qw(mix compile --warnings-as-errors)]],
    'verify:assets'    => [[qw(mix do tailwind koba + esbuild koba)]],
    'verify:test'      => [[qw(perl scripts/test_run.pl 3)]],
);
my $name = shift // '';
die "Unknown check.\n" unless exists $commands{$name} && !@ARGV;

# Only one complete run of the tests works at a time on one computer, also when a person or an agent starts
# it outside Koba. The others wait here in a line. The lock ends with this process. See #152.
my $lock;
if ($name eq 'verify:test' && !$ENV{KOBA_VERIFY_NO_LOCK}) {
    require Cwd;
    require File::Path;
    my $cache = $ENV{XDG_CACHE_HOME} // ($^O eq 'darwin' ? "$ENV{HOME}/Library/Caches" : "$ENV{HOME}/.cache");
    File::Path::make_path("$cache/koba");
    if (open($lock, '+>>', "$cache/koba/verify.lock")) {
        unless (flock($lock, LOCK_EX | LOCK_NB)) {
            seek($lock, 0, 0);
            my $owner = <$lock> // 'another process';
            chomp $owner;
            print "Another complete check works on this computer: $owner. This one waits in the line.\n";
            my $since = time;
            flock($lock, LOCK_EX) or die "Cannot wait for the other check.\n";
            print 'The other check ended after ' . (time - $since) . " seconds. This one starts now.\n";
        }
        truncate($lock, 0);
        seek($lock, 0, 0);
        my $old = select($lock); $| = 1; select($old);
        print {$lock} "process $$ in " . Cwd::getcwd() . "\n";
    }
}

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
