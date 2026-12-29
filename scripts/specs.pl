# Proves each criterion of the specs with a test that ran and passed (#40): `mise run checks:specs`.
#
#   perl scripts/specs.pl [--specs FOLDER] [--results FOLDER] [--gaps FILE] [--people FILE] [--other-content]
#
# A criterion is a line `Scenario: K1-AC1 ...` in a file of docs/specs. Its proof is a test that has the
# identifier in its name, and that ran and passed in the last complete run of the tests. This script reads
# the result files of that run (tmp/test-results, from scripts/test_run.pl). It does not read the text of
# the tests. A test that was skipped, excluded or not valid is not proof.
#
# scripts/spec_gaps.txt has the old gaps: one identifier in each line, then the reason. The list can only
# get shorter. A criterion without proof that is not in the list stops the check.
# scripts/spec_people.txt has the criteria that only a person can prove:
#   K1-AC1 | 2026-12-29 | NAME | what the person saw
#
# The results must be for the files of now. `--other-content` permits older results, for a look by hand.
# The first line of the output is the sentence for the owner. `tmp/test-results/specs.json` has all lines.
use strict;
use warnings;
use JSON::PP;
use Digest::SHA qw(sha256_hex);

my %option = (specs => 'docs/specs', results => 'tmp/test-results', gaps => 'scripts/spec_gaps.txt',
    people => 'scripts/spec_people.txt');
my $other = 0;
while (@ARGV) {
    my $word = shift;
    if ($word eq '--other-content') { $other = 1 }
    elsif ($word =~ /\A--(specs|results|gaps|people)\z/ && @ARGV) { $option{$1} = shift }
    else { die "usage: specs.pl [--specs FOLDER] [--results FOLDER] [--gaps FILE] [--people FILE] [--other-content]\n" }
}
$| = 1;

my $ID = qr/K[0-9]+-AC[0-9]+/;

# --- The criteria ---

my (%criterion, @order);
for my $path (sort glob("'$option{specs}'/*.md")) {
    open(my $file, '<', $path) or die "Cannot read $path.\n";
    while (my $line = <$file>) {
        next unless $line =~ /^\s*Scenario(?: Outline)?:\s*($ID)\b\s*(.*?)\s*$/;
        next if $criterion{$1};
        $criterion{$1} = { id => $1, spec => $path, title => $2, tests => [] };
        push @order, $1;
    }
    close $file;
}

unless (@order) {
    # Never "certified": nothing is proven here.
    print "no specs: $option{specs} has no criterion, so nothing is proven.\n";
    exit 0;
}

# --- The results of the tests ---

my $run = eval { decode_json(slurp("$option{results}/run.json")) };
stop("No complete run of the tests is in $option{results}. Run `mise run verify:test` first.")
    unless ref $run eq 'HASH';
stop('The last run of the tests had only some files. Run `mise run verify:test` first.') unless $run->{complete};
stop('The last run of the tests was stopped. Run `mise run verify:test` again.') if $run->{stopped};
my $now = content();
stop('The files changed after the last run of the tests, or during it. Run `mise run verify:test` again.')
    unless $other || ($run->{content} ne '' && $run->{content} eq $now);

my ($tests, %state) = (0);
for my $path (sort glob("'$option{results}'/part-*.jsonl")) {
    open(my $file, '<', $path) or die "Cannot read $path.\n";
    while (my $line = <$file>) {
        my $test = eval { decode_json($line) };
        next unless ref $test eq 'HASH' && defined $test->{name} && defined $test->{state};
        $tests++;
        $state{ $test->{state} }++;
        my %seen;
        for my $id (grep { !$seen{$_}++ } $test->{name} =~ /\b($ID)\b/g) {
            next unless $criterion{$id};
            push @{ $criterion{$id}{tests} }, { file => $test->{file}, name => $test->{name},
                state => $test->{state}, microseconds => $test->{microseconds} };
        }
    }
    close $file;
}
my @red = grep { ($run->{status}{$_} // 1) != 0 } 1 .. $run->{parts};

# --- The lists of the repository ---

my (%gap, @gap_order, %person, @errors);
for my $line (lines($option{gaps})) {
    my ($id, $reason) = $line =~ /\A($ID)\b\s*(.*)\z/ or do { push @errors, "$option{gaps}: not a criterion: $line"; next };
    push @gap_order, $id unless $gap{$id};
    $gap{$id} = $reason;
}
for my $line (lines($option{people})) {
    my ($id, $date, $name, $saw) = map { s/^\s+|\s+$//gr } split /\|/, $line, 4;
    if (($id // '') =~ /\A$ID\z/ && ($date // '') =~ /\A\d{4}-\d{2}-\d{2}\z/ && length($name // '') && length($saw // '')) {
        $person{$id} = { date => $date, name => $name, saw => $saw };
    }
    else { push @errors, "$option{people}: a line needs a criterion, a date, a name, and what the person saw: $line" }
}

# The list of old gaps can only get shorter. The list of the main branch of the server is the older one.
my $older = qx(git show "origin/HEAD:$option{gaps}" 2>/dev/null);
$older = qx(git show "origin/main:$option{gaps}" 2>/dev/null) if $?;
if ($? == 0) {
    my %old = map { /\A($ID)\b/ ? ($1 => 1) : () } split /\n/, $older;
    push @errors, "$option{gaps}: $_ is a new line. The list of old gaps can only get shorter"
        for grep { !$old{$_} } @gap_order;
}

# --- The result of each criterion ---

my %count;
for my $id (@order) {
    my $one = $criterion{$id};
    my @passed = grep { $_->{state} eq 'passed' } @{ $one->{tests} };
    my @failed = grep { $_->{state} eq 'failed' || $_->{state} eq 'invalid' } @{ $one->{tests} };
    $one->{result} =
          @failed       ? 'failed'
        : @passed       ? 'test'
        : $person{$id}  ? 'person'
        : exists $gap{$id} ? 'gap'
        :                 'missing';
    $one->{person} = $person{$id} if $one->{result} eq 'person';
    $one->{reason} = $gap{$id} if $one->{result} eq 'gap';
    $count{ $one->{result} }++;

    if ($one->{result} eq 'missing') {
        my @other = map { "$_->{state}: $_->{file}" } @{ $one->{tests} };
        push @errors, "$id has no proof ($one->{spec})" . (@other ? '. A test that did not run is not proof: ' . join(', ', @other) : '');
    }
    push @errors, "$id failed: $_->{file}: $_->{name}" for @failed;
    push @errors, "$option{gaps}: $id has proof now. Remove its line"
        if exists $gap{$id} && $one->{result} ne 'gap';
}
push @errors, "$option{gaps}: $_ is not a criterion of $option{specs}" for grep { !$criterion{$_} } @gap_order;
push @errors, "$option{people}: $_ is not a criterion of $option{specs}" for grep { !$criterion{$_} } sort keys %person;
push @errors, 'Part ' . join(', ', @red) . ' of the tests did not pass' if @red;

my $proven = ($count{test} // 0) + ($count{person} // 0);
my $all = scalar @order;

# --- The output ---

print "$proven of $all criteria have proof.\n";
printf "A test proves %d, and a person proves %d. Old gaps: %d. Failed: %d. Without proof and not in the list: %d.\n",
    map { $count{$_} // 0 } qw(test person gap failed missing);
printf "The run had %d tests: %s.\n", $tests, join(', ', map { "$state{$_} $_" } sort keys %state) || 'none';
print "Passing tests prove the written criteria. They do not prove that the software has no faults.\n";
print "The results are not for the files of now, so this is not the proof of a release.\n"
    if $other && $run->{content} ne $now;
for my $result (qw(gap person)) {
    my @list = grep { $criterion{$_}{result} eq $result } @order;
    next unless @list;
    print $result eq 'gap' ? "Not proven, old gaps:\n" : "Proven by a person:\n";
    for my $id (@list) {
        my $one = $criterion{$id};
        my $text = $result eq 'gap' ? $one->{reason} : "$one->{person}{date}, $one->{person}{name}: $one->{person}{saw}";
        print "  $id ($one->{spec})" . (length $text ? ": $text" : '') . "\n";
    }
}

if (open(my $file, '>', "$option{results}/specs.json")) {
    print {$file} JSON::PP->new->canonical->encode({
        proven => $proven, criteria => $all, tests => $tests, content => $run->{content},
        other_content => ($other && $run->{content} ne $now) ? JSON::PP::true : JSON::PP::false,
        errors => \@errors, list => [ map { $criterion{$_} } @order ],
    }), "\n";
    close $file;
}

if (@errors) {
    print "The check of the specs failed:\n";
    print "  $_\n" for @errors;
    exit 1;
}
exit 0;

sub stop {
    my ($text) = @_;
    print scalar(@order) . " criteria, and none has proof from this run.\n$text\n";
    exit 1;
}

sub slurp {
    my ($path) = @_;
    open(my $file, '<', $path) or die "no file\n";
    local $/;
    return scalar <$file>;
}

# The lines of a list, without comments and empty lines. No file is an empty list.
sub lines {
    my ($path) = @_;
    open(my $file, '<', $path) or return;
    my @lines = grep { length && !/^#/ } map { s/^\s+|\s+$//gr } <$file>;
    close $file;
    return @lines;
}

# The same text as in scripts/test_run.pl.
sub content {
    my $head = qx(git rev-parse --verify HEAD 2>/dev/null);
    return '' if $? || $head !~ /\A([0-9a-f]{40,64})\s*\z/;
    my $commit = $1;
    my $changes = qx(git --no-optional-locks status --porcelain -z --untracked-files=all 2>/dev/null);
    return '' if $?;
    return $commit if $changes eq '';
    my $difference = qx(git --no-optional-locks diff HEAD 2>/dev/null);
    return '' if $?;
    return "$commit+" . sha256_hex($changes . $difference);
}
