# Runs the checks of a ticket: the secret scan, the format, the compiler, and only the tests of the changed code.
#
#   perl scripts/related.pl [BASE]
#
# BASE is the commit of the base. Without it, KOBA_BASE gives it, or the place where this branch left the
# default branch of the server. `.koba/related.md` has the rule of the repository:
#
#   Skip: PATTERN     a change of these files needs no test, for example a document
#   Wide: PATTERN     a change of these files runs all tests, for example the configuration
#
# A changed file that this script cannot connect to a test also runs all tests. The output says which
# tests ran and why. The complete check, `mise run verify`, runs one time for each release.
use strict;
use warnings;

my $RULE = '.koba/related.md';
# More test files than this are not "the related tests" any more.
my $MOST = 60;

$| = 1;
my $base = shift // $ENV{KOBA_BASE} // '';
$base = base() if $base eq '';
die "Koba cannot find the base commit. Give it as the first word.\n" if $base eq '';

my (@skip, @wide);
if (open(my $file, '<', $RULE)) {
    while (my $line = <$file>) {
        push @skip, pattern($1) if $line =~ /^Skip:\s*(\S+)\s*$/;
        push @wide, [pattern($1), $1] if $line =~ /^Wide:\s*(\S+)\s*$/;
    }
    close $file;
}
else {
    print "The repository has no file $RULE, so no rule limits the tests.\n";
}

my @changed = changed($base);
my (%tests, @reasons, $wide);

for my $path (@changed) {
    if (grep { $path =~ $_ } @skip) {
        push @reasons, "$path: no test, the rule in $RULE skips it";
    }
    elsif (my ($rule) = grep { $path =~ $_->[0] } @wide) {
        $wide //= "$path changed, and the rule `Wide: $rule->[1]` in $RULE asks for all tests";
    }
    elsif (!-e $path) {
        # The tests that named a removed file fail in the compiler, or they are in this change.
        push @reasons, "$path: removed";
    }
    elsif ($path =~ m{^test/.*_test\.exs$}) {
        $tests{$path} //= 'this test changed';
    }
    elsif ($path =~ m{^lib/(.+)\.ex$}) {
        my @found = for_source($path, $1);
        if (@found) { $tests{ $_->[0] } //= $_->[1] for @found }
        else { $wide //= "Koba cannot connect $path to a test" }
    }
    else {
        $wide //= "Koba cannot connect $path to a test";
    }
}

$wide //= 'more than ' . $MOST . ' test files are related to this change' if keys %tests > $MOST;

print "Base: $base\n";
print 'Changed files: ' . scalar(@changed) . "\n";
print "  $_\n" for @reasons;

# A new copy has no packages, for example in a virtual machine of Koba (#118).
step('The packages', qw(mix deps.get)) unless -d 'deps';
step('The stories', qw(perl scripts/verify_check.pl check:stories));
step('The secret scan', qw(perl scripts/verify_check.pl security:secrets));
step('The format and the compiler', qw(perl scripts/verify_check.pl verify:static));

if ($wide) {
    print "ALL TESTS RUN, because $wide.\n";
    step('The assets', qw(perl scripts/verify_check.pl verify:assets));
    step('All tests', qw(perl scripts/verify_check.pl verify:test));
    print "All tests passed for this change. The wider set of the rule in $RULE was used.\n";
}
elsif (%tests) {
    print "RELATED TESTS:\n";
    print "  $_: $tests{$_}\n" for sort keys %tests;
    local $ENV{KOBA_TEST_FILES} = join(' ', sort keys %tests);
    step('The related tests', qw(perl scripts/test_run.pl 1));
    print 'The related tests passed: ' . scalar(keys %tests) . " files. The complete check runs with the release.\n";
}
else {
    print "No test is related to this change. The complete check runs with the release.\n";
}
record(0);
exit 0;

# The place where this branch left the default branch of the server.
sub base {
    my $head = qx(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null);
    chomp $head;
    $head = 'origin/main' if $head eq '';
    my $commit = qx(git merge-base HEAD "$head" 2>/dev/null);
    chomp $commit;
    return $commit =~ /\A[0-9a-f]{40,64}\z/ ? $commit : '';
}

# The files of the commits after the base, and the files that are not in a commit yet.
sub changed {
    my ($from) = @_;
    my %all;
    for my $command ("git diff --name-only -z $from...HEAD", 'git diff --name-only -z HEAD',
        'git ls-files --others --exclude-standard -z') {
        my $text = qx($command);
        die "Git could not list the changed files.\n" if $?;
        $all{$_} = 1 for grep { length } split /\0/, $text;
    }
    return sort keys %all;
}

# The test file with the same name, and each test that names the module of this file.
sub for_source {
    my ($path, $name) = @_;
    my @found;
    my $own = "test/${name}_test.exs";
    push @found, [$own, "the test of $path"] if -f $own;

    open(my $file, '<', $path) or return @found;
    my ($module) = map { /^\s*defmodule\s+([A-Z][\w.]*)/ ? $1 : () } <$file>;
    close $file;
    return @found unless $module;

    open(my $git, '-|', 'git', 'grep', '-l', '-w', '-F', $module, '--', 'test') or return @found;
    while (my $test = <$git>) {
        chomp $test;
        next unless $test =~ /_test\.exs$/ && $test ne $own;
        push @found, [$test, "it names $module, which $path defines"];
    }
    close $git;
    return @found;
}

# `**` is each number of folders, and `*` is a part of one name.
sub pattern {
    my ($glob) = @_;
    my $regex = quotemeta $glob;
    $regex =~ s{\\\*\\\*\\/}{(?:.*/)?}g;
    $regex =~ s{\\\*\\\*}{.*}g;
    $regex =~ s{\\\*}{[^/]*}g;
    return qr/\A$regex\z/;
}

sub step {
    my ($title, @command) = @_;
    print "Koba runs: $title\n";
    my $result = system { $command[0] } @command;
    return if $result == 0;
    my $status = $result == -1 ? 127 : $result & 127 ? 128 + ($result & 127) : $result >> 8;
    print "$title failed.\n";
    record($status);
    exit $status;
}

# For priv/work/program.pl, as scripts/verify_check.pl does it.
sub record {
    my ($status) = @_;
    my $folder = $ENV{KOBA_VERIFY_RESULTS} or return;
    my $head = qx(git rev-parse --verify HEAD);
    chomp $head;
    my $clean = qx(git --no-optional-locks status --porcelain -z --untracked-files=all) eq '';
    my $commit = $clean && $head eq ($ENV{KOBA_VERIFY_REVISION} // '') ? $head : '';
    open(my $file, '>', "$folder/verify:related-1.json") or return;
    printf {$file} '{"name":"verify:related","status":%d,"attempt":1,"seconds":%d,"commit":"%s"}',
        $status, time - $^T, $commit;
    close $file;
    return;
}
