"""
    HANDLERS

The handlers (`Handler`) in the order in which the recording, the selection
and `explain` ask them.  A handler reads what the handlers before it found
(`changed`).  A change that runs every test item ends the selection where
it is found: the handlers whose change is cheap to find come before the
methods are compared (`Dispatch`).  A test item gives the first reason that
it runs for, and `explain` shows the changes in this order.
"""
const HANDLERS = (ItemState(), Environment(), Bindings(), Dispatch(), Definitions(), LoadTime(), Piracy(), Macros(),
    Exports(), Reflection())
