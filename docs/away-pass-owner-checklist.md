# Away pass: owner checklist (K1024)

These are the checks the offline suite can't do. They need a person at a real Mac. Use a throwaway Paper server on
127.0.0.1 with a small made-up world, here called Made-up Server, and nobody else on it. Never use a real server.
Delete the throwaway server when you're done.

Before you start: build and open GilaMonster, add Made-up Server, accept its EULA, and turn on session access in
**Settings > Session access**. Each step says what you should see. Write down any step where you saw something else.

Every time a step below says to make a pass, type your Mac password in **Your Mac password** before pressing Make
Pass.

## Your Mac password (K1115)

P1. Open **Away Pass…**, pick Made-up Server, leave the password field empty and press Return. It says "Couldn't make
    the pass." and asks you to type your Mac password, with the focus in the field. No pass is made.
P2. Type a wrong password and press Return. After a moment it says that isn't the password for this Mac account, the
    field is empty again, and no pass is made.
P3. Type your real Mac password and press Return. The window says it's checking your password, then closes, and a
    notice says the pass was made. End the pass from the menu bar.
P4. With VoiceOver on, repeat P2. VoiceOver reads the field as "Your Mac password" with its hint, and reads the error.
P5. Type a wrong password 5 times. The fifth says too many wrong passwords and to try again in 1 minute. Type the
    right password straight away: still refused. Wait a minute, type the right password, and the pass is made. End it.
    Each wrong try here also counts toward macOS's own limit for your account, so stop after 5.
P6. From another Mac, connect with your remote desktop sharing app and repeat P2 and P3 over it. The field takes your
    typing, a wrong password is refused, and the right one makes the pass. End it.
P7. Type a password but don't press Return. Click another app: the field is empty when you come back. Type again, lock
    the screen and unlock it: empty again. Type again and wait a minute without typing: the field empties and says it
    was cleared, and VoiceOver reads that line.

## Make a pass by keyboard only

1. Press Control-F8 to reach the menu bar, use the arrow keys to get to the leaf, and press Return.
2. Arrow down to **Away Pass…** and press Return. The window opens with the server picker focused.
3. Use Tab and the arrow keys to pick Made-up Server, set **Ends** to about 5 minutes away, and set **Most actions**
   to 2. The line under the quick buttons says the clock time and "in 5 minutes".
4. Tab to the **1 Hour** quick button and press Space. The end line changes to an hour away.
5. Press Esc. The window closes and no pass is made: the menu still shows **Away Pass…**.
6. Open the window again, set it back to about 5 minutes and 2 actions, wait until under 5 minutes are left, and press
   Return. It says "Couldn't make the pass." and that the end is less than 5 minutes away. No pass is made.
7. Set the end to 6 minutes away, Tab to **Your Mac password**, type it and press Return. The window closes, a notice
   says the pass was made, and the menu shows the status line, **End Away Pass** and no **Away Pass…**.

## VoiceOver

8. Turn on VoiceOver (Command-F5) and open the window from Settings with **Make an Away Pass…**.
9. Move through the window. Check it reads the server picker with its hint, Ends with "Between 5 minutes and 12 hours
   from now", each quick button as "End in 1 hour" and so on, the end line, "Most actions" with its number and hint,
   the "Before you make it" heading and its lines, "Your Mac password" with its hint, and Cancel and Make Pass.
10. Press a quick button. VoiceOver says the new end line.
11. Make the pass fail as in step 6. VoiceOver reads the error, starting "Couldn't make the pass."
12. Open the menu bar leaf with VoiceOver on. It reads the status line and **End Away Pass**. Turn VoiceOver off.

## One real notice per action

13. With a pass running on Made-up Server and nobody joined, run:
    `"/Applications/GilaMonster.app/Contents/MacOS/gilamonster-session" --as "Checklist" start --server "Made-up Server"`
14. The server starts without an ask. One notice names the server and says 1 of 2. The console has a line starting
    "Away pass, and nobody was online:". The menu has one action line.
15. Run the same command with `restart`. One more notice, 2 of 2, and a second notice that the pass used its last
    action. The menu shows the ended line and **Away Pass…** again.
16. Run `stop` the same way. This time GilaMonster asks, since the pass has ended. Press **Deny**.

## End from the menu bar

17. Make a new pass, then choose **End Away Pass** in the menu bar leaf. The menu shows the ended line, and a session
    `stop` asks again.
18. Make a new pass. Check **Revoke Today's Allows** reads "Revoke Today's Allows and End Away Pass", choose it, and
    check the pass has ended.

## A real 5-minute pass

19. Make a pass on Made-up Server ending 5 minutes away, with 4 actions. Note the end time.
20. Run one `restart` through the session client. It goes ahead without asking.
21. Wait past the end time without touching anything. Within a minute of it, a notice says the pass's time ran out and
    the menu shows the ended line.
22. Run `restart` again. GilaMonster asks. Press **Deny**.

## Quit ends it

23. Make a pass, then quit GilaMonster from the menu bar and open it again.
24. The menu shows **Away Pass…** and no pass. A session `restart` asks.

## Sleep and wake

25. Make a pass ending 5 minutes away. Put the Mac to sleep from the Apple menu and leave it asleep for more than 5
    minutes.
26. Wake the Mac. Before running anything, open the menu bar leaf. The pass has ended because its time ran out.
27. Run `restart` through the session client. GilaMonster asks. Press **Deny**.

## Afterwards

28. Stop Made-up Server, take it out of GilaMonster and delete its folder. Turn session access off if you don't use it.
