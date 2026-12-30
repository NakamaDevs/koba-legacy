# Starts the PostgreSQL servers of compose.yaml. A server that answers already does not start again.
#
#   perl scripts/db_start.pl [SERVICE ...]
#
# Without a name, all services with PostgreSQL count. For each one, this script asks the server on
# 127.0.0.1 and the port of compose.yaml, with the user of compose.yaml. When all servers answer, it starts
# nothing. So the checks also work where no Docker is, for example in a virtual machine of Koba that has
# its own PostgreSQL on the same ports (#118). Only when a server does not answer, `docker compose` starts
# the services, as before.
use strict;
use warnings;
use IO::Socket::INET;

my $FILE = 'compose.yaml';
my %wanted = map { $_ => 1 } @ARGV;

# The services of compose.yaml with a port for 5432: the name, the port, and the user.
my (@servers, $server);
# Without the file, Docker gives its own message.
open(my $file, '<', $FILE) or start();
while (my $line = <$file>) {
    if ($line =~ /^  ([\w-]+):\s*$/) {
        $server = { name => $1, user => 'postgres' };
    }
    elsif ($line =~ /^\S/) {
        undef $server;
    }
    next unless $server;
    $server->{user} = $1 if $line =~ /POSTGRES_USER:\s*["']?(\w+)/;
    if ($line =~ /\b(\d{2,5}):5432\b/ && !$server->{port}) {
        $server->{port} = $1;
        push @servers, $server;
    }
}
close $file;
@servers = grep { $wanted{ $_->{name} } } @servers if %wanted;
die "$FILE has no such service with PostgreSQL.\n" unless @servers;

my @silent = grep { !answers($_) } @servers;
unless (@silent) {
    print 'PostgreSQL answers already on the port ' . join(' and ', map { $_->{port} } @servers)
        . ", so nothing starts.\n";
    exit 0;
}
print 'PostgreSQL does not answer on the port ' . join(' and ', map { $_->{port} } @silent) . ".\n";
start();

sub start {
    exec('docker', 'compose', 'up', '-d', '--wait', @ARGV) or die "Docker is not there to start PostgreSQL.\n";
}

# The first message of the protocol, with the user. A PostgreSQL server that accepts this user from here
# answers with `R`. This needs no program of PostgreSQL on this computer, and it sends no password.
sub answers {
    my ($server) = @_;
    my $socket = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $server->{port}, Timeout => 3)
        or return 0;
    # A program that closes the connection at once is not PostgreSQL.
    local $SIG{PIPE} = 'IGNORE';
    my $body = pack('N', 196608) . "user\0$server->{user}\0database\0postgres\0\0";
    print {$socket} pack('N', 4 + length $body) . $body;
    $socket->flush;
    my $answer = '';
    eval {
        local $SIG{ALRM} = sub { die "time\n" };
        alarm 3;
        sysread($socket, $answer, 1);
        alarm 0;
    };
    close $socket;
    return $answer eq 'R';
}
