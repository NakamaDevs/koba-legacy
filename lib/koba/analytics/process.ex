defmodule Koba.Analytics.Process do
  @moduledoc false

  # The supervisor uses no shell. It stops the process group on timeout or when its input closes.
  @supervisor ~S'''
  use strict;
  use warnings;
  use POSIX qw(WNOHANG);
  use Time::HiRes qw(time);
  my ($milliseconds, @command) = @ARGV;
  umask 0077;
  my $pid = fork();
  exit 127 unless defined $pid;
  if ($pid == 0) {
    setpgrp(0, 0);
    open(STDIN, '<', '/dev/null') or exit 126;
    open(STDERR, '>&', \*STDOUT);
    { no warnings; exec { $command[0] } @command; }
    exit 127;
  }
  my $end = time() + $milliseconds / 1000;
  my $stop = sub {
    my ($status) = @_;
    kill 'TERM', -$pid;
    select(undef, undef, undef, 0.1);
    kill 'KILL', -$pid;
    waitpid($pid, 0);
    exit $status;
  };
  while (1) {
    if (waitpid($pid, WNOHANG) == $pid) {
      my $status = $?;
      exit($status & 127 ? 128 + ($status & 127) : $status >> 8);
    }
    $stop->(124) if time() >= $end;
    my $ready = '';
    vec($ready, fileno(STDIN), 1) = 1;
    if (select($ready, undef, undef, 0.05) > 0) {
      $stop->(143) unless sysread(STDIN, my $ignored, 1024);
    }
  }
  '''

  @limit 6_000_000

  def run(executable, args, root, timeout, database) do
    lock = {{__MODULE__, database}, self()}

    if :global.set_lock(lock, [node()], 0) do
      try do
        start(executable, args, root, timeout)
      after
        :global.del_lock(lock, [node()])
      end
    else
      {:error, :busy}
    end
  end

  defp start(executable, args, root, timeout) do
    case System.find_executable("perl") do
      nil ->
        {:error, :unavailable}

      perl ->
        task = Task.async(fn -> execute(perl, executable, args, root, timeout) end)

        case Task.yield(task, timeout + 2_000) || Task.shutdown(task, :brutal_kill) do
          {:ok, result} -> result
          _ -> {:error, :timeout}
        end
    end
  end

  defp execute(perl, executable, args, root, timeout) do
    env =
      for(
        {key, _} <- System.get_env(),
        key not in ["HOME", "TMPDIR"],
        do: {String.to_charlist(key), false}
      ) ++
        [{~c"HOME", String.to_charlist(root)}, {~c"TMPDIR", String.to_charlist(root)}]

    port =
      Koba.Program.open({:spawn_executable, perl}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        cd: root,
        env: env,
        args: ["-e", @supervisor, Integer.to_string(timeout), executable | args]
      ])

    collect(port, "")
  rescue
    _ -> {:error, :unavailable}
  catch
    _, _ -> {:error, :unavailable}
  end

  defp collect(port, output) do
    receive do
      {^port, {:data, data}} when byte_size(output) + byte_size(data) <= @limit ->
        collect(port, output <> data)

      {^port, {:data, _}} ->
        Port.close(port)
        {:error, :limit}

      {^port, {:exit_status, status}} ->
        {:ok, {output, status}}
    end
  end
end
